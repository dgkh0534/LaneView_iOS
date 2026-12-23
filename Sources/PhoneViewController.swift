import UIKit
import MapKit
import CoreLocation
import AudioToolbox
import AVFoundation
import Speech

// MARK: - Unified Apple Typography (100% SF Pro & SF Pro Rounded)
enum AppleFont {
    static func sf(_ size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }

    static func rounded(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let desc = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: desc, size: size)
        }
        return base
    }

    static func monoDigits(_ size: CGFloat, weight: UIFont.Weight = .bold) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func buttonTransformer(size: CGFloat, weight: UIFont.Weight = .semibold, rounded: Bool = false) -> UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = rounded ? AppleFont.rounded(size, weight: weight) : AppleFont.sf(size, weight: weight)
            return out
        }
    }
}

// MARK: - Unified Light / Dark Theme System
enum AppThemeMode: Int {
    case auto = 0
    case light = 1
    case dark = 2

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .auto:
            let hour = Calendar.current.component(.hour, from: Date())
            return (hour >= 18 || hour < 6) ? .dark : .light
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppTheme {
    private static let modeKey = "lv132_theme_mode"
    private static let trafficKey = "lv150_show_traffic"
    private static let laneMarkingsKey = "lv150_show_lane_markings"
    private static let drivingPoisKey = "lv150_show_driving_pois"
    private static let avoidTollsKey = "lv172_avoid_tolls"
    private static let avoidHighwaysKey = "lv172_avoid_highways"
    private static let camAlertMetersKey = "lv172_cam_alert_m"

    static var mode: AppThemeMode {
        get { AppThemeMode(rawValue: UserDefaults.standard.integer(forKey: modeKey)) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    static var showTraffic: Bool {
        get { UserDefaults.standard.bool(forKey: trafficKey) }
        set { UserDefaults.standard.set(newValue, forKey: trafficKey) }
    }

    static var showLaneMarkings: Bool {
        get {
            if UserDefaults.standard.object(forKey: laneMarkingsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: laneMarkingsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: laneMarkingsKey) }
    }

    static var showDrivingPOIs: Bool {
        get {
            if UserDefaults.standard.object(forKey: drivingPoisKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: drivingPoisKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: drivingPoisKey) }
    }

    static var avoidTolls: Bool {
        get { UserDefaults.standard.bool(forKey: avoidTollsKey) }
        set { UserDefaults.standard.set(newValue, forKey: avoidTollsKey) }
    }

    static var avoidHighways: Bool {
        get { UserDefaults.standard.bool(forKey: avoidHighwaysKey) }
        set { UserDefaults.standard.set(newValue, forKey: avoidHighwaysKey) }
    }

    static var cameraAlertMeters: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: camAlertMetersKey)
            return [300, 500, 800].contains(v) ? v : 500
        }
        set { UserDefaults.standard.set(newValue, forKey: camAlertMetersKey) }
    }

    static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    static let cardBg = dynamic(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.96),
        dark: UIColor(red: 24/255, green: 30/255, blue: 42/255, alpha: 0.95)
    )
    static let sheetBg = dynamic(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        dark: UIColor(red: 18/255, green: 23/255, blue: 34/255, alpha: 1.0)
    )
    static let subtleBg = dynamic(
        light: UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1.0),
        dark: UIColor(red: 34/255, green: 42/255, blue: 58/255, alpha: 1.0)
    )
    static let border = dynamic(
        light: UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 0.9),
        dark: UIColor(red: 56/255, green: 68/255, blue: 90/255, alpha: 0.9)
    )
    static let textPrimary = dynamic(
        light: UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0),
        dark: UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1.0)
    )
    static let textSecondary = dynamic(
        light: UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 1.0),
        dark: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0)
    )
    static let iconPrimary = dynamic(
        light: UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0),
        dark: UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1.0)
    )
    static let accentCyan = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1.0)
    static let accentGreen = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1.0)
    static let accentRed = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0)
    static let routeBannerBg = dynamic(
        light: UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 1.0),
        dark: UIColor(red: 15/255, green: 45/255, blue: 68/255, alpha: 1.0)
    )
}

// MARK: - Persistence Models
struct SavedPlaceItem: Codable, Equatable {
    let id: String
    var name: String
    var address: String
    var latitude: Double
    var longitude: Double
    var category: String
}

final class PlacesStore {
    static let shared = PlacesStore()
    private let savedKey = "lv131_saved_places"
    private let recentKey = "lv131_recent_places"
    private let homeKey = "lv131_home_place"
    private let workKey = "lv131_work_place"

    var saved: [SavedPlaceItem] {
        get { load(key: savedKey) }
        set { save(newValue, key: savedKey) }
    }

    var recent: [SavedPlaceItem] {
        get { load(key: recentKey) }
        set { save(Array(newValue.prefix(15)), key: recentKey) }
    }

    var home: SavedPlaceItem? {
        get { loadSingle(key: homeKey) }
        set { saveSingle(newValue, key: homeKey) }
    }

    var work: SavedPlaceItem? {
        get { loadSingle(key: workKey) }
        set { saveSingle(newValue, key: workKey) }
    }

    func addRecent(_ item: SavedPlaceItem) {
        var list = load(key: recentKey).filter { $0.name != item.name }
        list.insert(item, at: 0)
        recent = list
    }

    func addFavorite(_ item: SavedPlaceItem) {
        var list = saved.filter { $0.id != item.id }
        list.insert(item, at: 0)
        saved = list
    }

    func updateFavorite(at index: Int, with item: SavedPlaceItem) {
        var list = saved
        guard index >= 0 && index < list.count else { return }
        list[index] = item
        saved = list
    }

    func removeFavorite(at index: Int) {
        var list = saved
        guard index >= 0 && index < list.count else { return }
        list.remove(at: index)
        saved = list
    }

    private func load(key: String) -> [SavedPlaceItem] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let arr = try? JSONDecoder().decode([SavedPlaceItem].self, from: data) else { return [] }
        return arr
    }

    private func save(_ items: [SavedPlaceItem], key: String) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func loadSingle(key: String) -> SavedPlaceItem? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let item = try? JSONDecoder().decode(SavedPlaceItem.self, from: data) else { return nil }
        return item
    }

    private func saveSingle(_ item: SavedPlaceItem?, key: String) {
        if let item = item, let data = try? JSONEncoder().encode(item) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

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

private enum SheetDetent: Equatable {
    case collapsed
    case medium
    case expanded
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

final class PhoneViewController: UIViewController, MKMapViewDelegate, AVSpeechSynthesizerDelegate, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {

    private let mapView = MKMapView()
    private let adasRoadView = AdasRoadView()
    private var isAdasMode = false

    private var telemetryObserver: NSObjectProtocol?
    private var hasCenteredOnRealGPS = false
    private var lastOverspeedBeepTime: Date = .distantPast
    private var lastOverspeedVoiceTime: Date = .distantPast
    private var lastOsmNodeIds: [Int64] = []
    private var lastOsmRoadIds: [Int64] = []
    private var osmAnnotations: [RoadAlertAnnotation] = []
    private var structureAnnotations: [RoadStructureAnnotation] = []
    private var laneMarkingOverlays: [LaneMarkingPolyline] = []
    private var lastCameraAlertTime: Date = .distantPast
    private var pipTopNormalConstraint: NSLayoutConstraint?
    private var pipTopBelowGuidanceConstraint: NSLayoutConstraint?
    private var pipTopBelowCamBadgeConstraint: NSLayoutConstraint?
    private var pipWidthConstraint: NSLayoutConstraint?
    private var pipHeightConstraint: NSLayoutConstraint?
    private var isPipCompact = false
    private var camBadgeTopNormalConstraint: NSLayoutConstraint?
    private var camBadgeTopBelowGuidanceConstraint: NSLayoutConstraint?
    private var adasBackTopNormalConstraint: NSLayoutConstraint?
    private var adasBackTopBelowGuidanceConstraint: NSLayoutConstraint?
    private var isHudMirrorMode = false
    private weak var activeToastView: UIView?

    private static let etaClockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    // Telemetry UI diffing caches (avoid redundant UIKit work at 7.5Hz AI Vision cadence)
    private var lastDisplayedSpeed: Int = -1
    private var lastDisplayedLimit: Int = -1
    private var lastDisplayedOverspeed: Bool = false
    private var lastDisplayedGpsDetail: String = ""
    private var lastDisplayedVehicleSummary: String = ""
    private var lastDisplayedAiActive: Bool? = nil
    private var lastDisplayedRoadName: String = ""
    private var lastTripRenderTime: Date = .distantPast

    private var is3DMode = true
    private var isAudioMuted = false
    private var activeDestination: SavedPlaceItem?
    private var activeRoute: UnifiedNavRoute?
    private var candidateRoutes: [UnifiedNavRoute] = []
    private var selectedRouteIndex: Int = 0
    private var routeOverlays: [NavRoutePolyline] = []
    private var currentNavMode: NavigationVehicleMode = .car
    private var liveRemainingSec: TimeInterval = 0
    private var liveRemainingDistM: Double = 0
    private var activeRoutePolyline: MKPolyline?
    private var currentDestAnnotation: DestinationAnnotation?
    private var isNavigating = false
    private var activeStepIndex = 0
    private var lastSpokenStepKey = ""
    private var lastRerouteTime: Date = .distantPast
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var lastSpokenAdasCueId: Int = 0
    private var lastAdasSpeechTime: Date = .distantPast
    // Driver Fatigue Continuous-Driving Timer (2h daytime / 1h30 late-night 22:00-05:00, resets after 10-min rest)
    private var continuousDriveSeconds: TimeInterval = 0
    private var lastDriveTickTime: Date? = nil
    private var stoppedRestSince: Date? = nil
    private var lastContinuousFatigueAlertAt: Date = .distantPast
    private var continuousFatigueBannerUntil: Date = .distantPast

    // Floating Top Controls
    private let menuBtn = UIButton(type: .system)
    private let adasBackBtn = UIButton(type: .system)
    private let adasToggleBtn = UIButton(type: .system)
    private let rightStack = UIStackView()
    private let audioBtn = UIButton(type: .system)
    private let toggle3DBtn = UIButton(type: .system)
    private let hudMirrorBtn = UIButton(type: .system)
    private let aiCamBtn = UIButton(type: .system)
    private let zoomInBtn = UIButton(type: .system)
    private let zoomOutBtn = UIButton(type: .system)
    private let aiCameraPip = AiCameraPipView()
    private var lastAnnouncedSignTime: Date?

    // Waze Full-Width Black Top Turn + Lane Guidance Banner (shown during active route)
    private let laneGuidanceCard = UIView()
    private let turnIconView = UIImageView()
    private let turnDistLabel = UILabel()
    private let turnRoadLabel = UILabel()
    private let laneArrowsStack = UIStackView()
    private let nextTurnStrip = UIView()
    private let nextTurnLabel = UILabel()
    private let nextTurnIconView = UIImageView()
    private var rightStackNormalTopConstraint: NSLayoutConstraint?
    private var rightStackBelowGuidanceConstraint: NSLayoutConstraint?

    // Bottom Left HUD (Clean — NO "Khoảng cách tối thiểu" bar)
    private let recenterBtn = UIButton(type: .system)
    private let speedCircle = UIView()
    private let speedNumLabel = UILabel()
    private let speedUnitLabel = UILabel()
    private let limitCircle = UIButton(type: .system)

    // GOFA Glassmorphic Toolbar Containers & Floating Pills
    private let gofaActionRail = UIVisualEffectView()
    private let gofaZoomRail = UIVisualEffectView()
    private var gofa3DDivider: UIView?
    private var gofaHudMirrorDivider: UIView?
    private let gofaCameraBadge = UIView()
    private let gofaCameraDistLabel = UILabel()
    private let gofaCameraSubLabel = UILabel()
    private let roadNamePill = UIVisualEffectView()
    private let roadNameLabel = UILabel()
    private let roadNameIcon = UIImageView()
    private var roadNamePillBottomConstraint: NSLayoutConstraint?

    // Bottom Right Report Alert Button
    private let alertBtn = UIButton(type: .system)

    // Bottom Sheet (Waze 3-Detent: Collapsed / Medium / Expanded)
    private let sheetBackdropView = UIView()
    private let bottomSheet = UIView()
    private let sheetClipContainer = UIView()
    private var bottomSheetHeightConstraint: NSLayoutConstraint?
    private var speedCircleBottomConstraint: NSLayoutConstraint?
    private var alertBtnBottomConstraint: NSLayoutConstraint?
    private var sheetDetent: SheetDetent = .medium
    private var sheetPanStartHeight: CGFloat = 0
    private var sheetPanGesture: UIPanGestureRecognizer?
    private let sheetHaptic = UISelectionFeedbackGenerator()
    private let recentSectionContainer = UIView()
    private let recentHeaderLabel = UILabel()
    private let recentTableView = UITableView(frame: .zero, style: .plain)
    private var recentPlaces: [SavedPlaceItem] = []
    private var mapAutoRecenterTimer: Timer?
    private var autoThemeTimer: Timer?
    private var mapTapGesture: UITapGestureRecognizer?
    private let routeTextContainer = FadingTextContainerView()
    private let searchBarContainer = UIView()
    private let searchTriggerBtn = UIButton(type: .system)
    private let searchPlaceholderLabel = UILabel()
    private let voiceSearchBtn = UIButton(type: .system)
    private let avoidRouteBtn = UIButton(type: .system)
    private let drawerCamDistControl = UISegmentedControl(items: ["300m", "500m", "800m"])
    private let drawerAvoidTollsSwitch = UISwitch()
    private let drawerAvoidHighwaysSwitch = UISwitch()
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
    private let voiceAudioEngine = AVAudioEngine()
    private var voiceRecognitionReq: SFSpeechAudioBufferRecognitionRequest?
    private var voiceRecognitionTask: SFSpeechRecognitionTask?
    private var voiceSilenceTimer: Timer?
    private var isListeningVoice = false
    private var lastRecognizedVoiceText = ""
    private let routeBanner = UIView()
    private let routeTitleLabel = UILabel()
    private let routeSubLabel = UILabel()
    private let routeWazeBtn = UIButton(type: .system)
    private let routeClearBtn = UIButton(type: .system)
    private let carModeBtn = UIButton(type: .system)
    private let motorbikeModeBtn = UIButton(type: .system)
    private let routeModeRow = UIStackView()
    private let alongRouteBtn = UIButton(type: .system)
    private let shareEtaBtn = UIButton(type: .system)
    private let navActionsRow = UIStackView()
    private let altRoutesStack = UIStackView()
    private var routeBannerHeightConstraint: NSLayoutConstraint?
    private let routeModeDivider = UIView()
    private let chipRow = UIStackView()
    private let homeChip = UIButton(type: .system)
    private let workChip = UIButton(type: .system)
    private let addChip = UIButton(type: .system)

    // Menu Drawer
    private let drawerBackdrop = UIView()
    private let drawerPanel = UIView()
    private var drawerLeadingConstraint: NSLayoutConstraint?
    private let drawerGpsLabel = UILabel()
    private let drawerLaneInfoLabel = UILabel()
    private let drawerAiSwitch = UISwitch()
    private let drawerLaneMarkingsSwitch = UISwitch()
    private let drawerPoisSwitch = UISwitch()
    private let drawerTrafficSwitch = UISwitch()
    private let drawerLiveSwitch = UISwitch()
    private let drawerVehicleBtn = UIButton(type: .system)
    private let drawerThemeControl = UISegmentedControl(items: ["Tự động", "Sáng", "Tối"])
    private let tripDistValueLabel = UILabel()
    private let tripMaxSpeedValueLabel = UILabel()
    private let tripAvgSpeedValueLabel = UILabel()
    private let tripDurationValueLabel = UILabel()

    override var preferredStatusBarStyle: UIStatusBarStyle {
        if !laneGuidanceCard.isHidden {
            return .lightContent
        }
        return .default
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applySavedTheme()
        view.backgroundColor = AppTheme.sheetBg

        setupMap()
        setupAdasView()
        setupTopControls()
        setupLaneGuidanceCard()
        setupBottomHud()
        setupBottomSheet()
        setupDrawer()
        reloadRecentPlaces()

        speechSynthesizer.delegate = self
        UrbanGpsEngine.shared.start()
        autoThemeTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            guard let self = self, AppTheme.mode == .auto else { return }
            self.applySavedTheme()
        }

        telemetryObserver = NotificationCenter.default.addObserver(
            forName: TelemetryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshTelemetryUI()
        }
        refreshTelemetryUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applySavedTheme()
        syncCurrentInterfaceOrientation()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        applySheetDetent(sheetDetent, animated: false)
        syncAdasViewportInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if bottomSheetHeightConstraint?.constant ?? 0 < 40, view.bounds.height > 200 {
            applySheetDetent(sheetDetent, animated: false)
        }
        syncCompactOrientationControls()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self = self else { return }
            self.syncCompactOrientationControls(targetSize: size)
            self.updatePipDimensions(for: size)
            self.applySheetDetent(self.sheetDetent, animated: false)
            self.syncAdasViewportInsets()
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            self?.syncCurrentInterfaceOrientation()
        })
    }

    private func syncCurrentInterfaceOrientation() {
        let orientation = view.window?.windowScene?.interfaceOrientation ?? .portrait
        AdasVisionEngine.shared.updateVideoOrientation(for: orientation)
        aiCameraPip.updateOrientation(orientation)
        updatePipDimensions(for: view.bounds.size)
        syncCompactOrientationControls(targetSize: view.bounds.size)
    }

    private func syncCompactOrientationControls(targetSize: CGSize? = nil) {
        let sz = targetSize ?? view.bounds.size
        let isCompactHeight = sz.height > 100 && sz.height < 520
        // Hide zoom rail in compact Landscape (pinch-to-zoom works natively & prevents overlap with alertBtn)
        let shouldHideZoom = isAdasMode || isCompactHeight
        if gofaZoomRail.isHidden != shouldHideZoom {
            gofaZoomRail.isHidden = shouldHideZoom
        }
    }

    private func updatePipDimensions(for size: CGSize) {
        let isLandscape = size.width > size.height
        let showingTopExtras = !laneGuidanceCard.isHidden || !gofaCameraBadge.isHidden
        let targetW: CGFloat
        let targetH: CGFloat
        if isLandscape {
            targetW = isPipCompact ? 96 : 124
            targetH = isPipCompact ? 68 : 84
        } else if isPipCompact || showingTopExtras {
            targetW = 104
            targetH = 134
        } else {
            targetW = 120
            targetH = 158
        }
        pipWidthConstraint?.constant = targetW
        pipHeightConstraint?.constant = targetH
    }

    private func syncAdasViewportInsets() {
        let topBarMaxY: CGFloat
        if !laneGuidanceCard.isHidden {
            topBarMaxY = max(view.safeAreaInsets.top + 88, laneGuidanceCard.frame.maxY + 8)
        } else {
            topBarMaxY = view.safeAreaInsets.top + 56
        }
        let sheetH = bottomSheetHeightConstraint?.constant ?? sheetDetentHeight(for: sheetDetent)
        let clampedBottom = min(sheetH, sheetDetentHeight(for: .medium))
        adasRoadView.viewportInsets = UIEdgeInsets(top: topBarMaxY, left: 0, bottom: clampedBottom + 10, right: 0)
    }

    deinit {
        mapAutoRecenterTimer?.invalidate()
        autoThemeTimer?.invalidate()
        UIApplication.shared.isIdleTimerDisabled = false
        adasRoadView.stopAnimation()
        AdasVisionEngine.shared.stop()
        if let obs = telemetryObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func applySavedTheme() {
        let style = AppTheme.mode.interfaceStyle
        overrideUserInterfaceStyle = style
        view.window?.overrideUserInterfaceStyle = style
        drawerThemeControl.selectedSegmentIndex = AppTheme.mode.rawValue
        updateFloatingButtonBorders()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateFloatingButtonBorders()
        adasRoadView.setNeedsDisplay()
    }

    private func updateFloatingButtonBorders() {
        let borderCG = AppTheme.border.cgColor
        let glassBorderCG = AppTheme.border.withAlphaComponent(0.55).cgColor
        [menuBtn, laneGuidanceCard, homeChip, workChip, addChip].forEach {
            $0.layer.borderColor = borderCG
        }
        let glassEffect = makeGlassMaterialEffect()
        [gofaActionRail, gofaZoomRail, roadNamePill].forEach {
            $0.effect = glassEffect
            $0.layer.borderColor = glassBorderCG
        }
        if let menuBlur = menuBtn.viewWithTag(8801) as? UIVisualEffectView {
            menuBlur.effect = glassEffect
        }
    }

    // MARK: - 1. Clean Map Setup (No overlapping POI/label clutter, optional traffic)
    private func setupMap() {
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = self
        mapView.showsUserLocation = true
        mapView.showsCompass = false
        mapView.showsScale = false
        mapView.isPitchEnabled = true
        mapView.isRotateEnabled = true
        mapView.isZoomEnabled = true
        mapView.isScrollEnabled = true

        mapView.showsBuildings = false
        let mapTap = UITapGestureRecognizer(target: self, action: #selector(handleMapTapForAlternateRoute(_:)))
        mapTap.cancelsTouchesInView = false
        mapTap.delaysTouchesBegan = false
        mapTap.delaysTouchesEnded = false
        mapTap.delegate = self
        mapTapGesture = mapTap
        mapView.addGestureRecognizer(mapTap)
        applyMapConfiguration()

        view.addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: view.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let initCoord = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)
        let cam = MKMapCamera(lookingAtCenter: initCoord, fromDistance: 460, pitch: 60, heading: 0)
        mapView.setCamera(cam, animated: false)
    }

    private func applyMapConfiguration() {
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        config.showsTraffic = AppTheme.showTraffic
        if AppTheme.showDrivingPOIs {
            config.pointOfInterestFilter = MKPointOfInterestFilter(including: [
                .gasStation, .parking, .hospital, .pharmacy, .bank, .atm,
                .restaurant, .cafe, .hotel, .school, .university, .store,
                .publicTransport, .foodMarket
            ])
        } else {
            config.pointOfInterestFilter = .excludingAll
        }
        mapView.preferredConfiguration = config
    }

    // MARK: - 2. LaneView 3D ADAS View Setup
    private func setupAdasView() {
        adasRoadView.translatesAutoresizingMaskIntoConstraints = false
        adasRoadView.isHidden = true
        adasRoadView.alpha = 0
        view.addSubview(adasRoadView)
        NSLayoutConstraint.activate([
            adasRoadView.topAnchor.constraint(equalTo: view.topAnchor),
            adasRoadView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            adasRoadView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            adasRoadView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - 3. Floating Top Controls (GOFA Glassmorphic Capsule Rails)
    private func makeGlassMaterialEffect() -> UIBlurEffect {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        return UIBlurEffect(style: isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
    }

    private func makeHairlineDivider() -> UIView {
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = AppTheme.border.withAlphaComponent(0.55)
        line.heightAnchor.constraint(equalToConstant: 0.75).isActive = true
        return line
    }

    private func applyGlassStyling(to blurView: UIVisualEffectView, cornerRadius: CGFloat) {
        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.effect = makeGlassMaterialEffect()
        blurView.layer.cornerRadius = cornerRadius
        blurView.clipsToBounds = true
        blurView.layer.borderWidth = 1
        blurView.layer.borderColor = AppTheme.border.withAlphaComponent(0.55).cgColor
    }

    private func attachGlassBackdrop(to btn: UIButton, cornerRadius: CGFloat) {
        btn.backgroundColor = .clear
        let blur = UIVisualEffectView(effect: makeGlassMaterialEffect())
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        blur.layer.cornerRadius = cornerRadius
        blur.clipsToBounds = true
        blur.tag = 8801
        btn.insertSubview(blur, at: 0)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: btn.topAnchor),
            blur.leadingAnchor.constraint(equalTo: btn.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: btn.trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: btn.bottomAnchor)
        ])
    }

    private func setupTopControls() {
        let menuSymbol = UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        menuBtn.translatesAutoresizingMaskIntoConstraints = false
        menuBtn.tintColor = AppTheme.iconPrimary
        menuBtn.setImage(menuSymbol, for: .normal)
        menuBtn.layer.cornerRadius = 14
        menuBtn.layer.borderWidth = 1
        menuBtn.layer.borderColor = AppTheme.border.withAlphaComponent(0.55).cgColor
        menuBtn.layer.shadowColor = UIColor.black.cgColor
        menuBtn.layer.shadowOpacity = 0.18
        menuBtn.layer.shadowRadius = 10
        menuBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        attachGlassBackdrop(to: menuBtn, cornerRadius: 14)
        if let imgView = menuBtn.imageView { menuBtn.bringSubviewToFront(imgView) }
        menuBtn.addTarget(self, action: #selector(openDrawer), for: .touchUpInside)
        view.addSubview(menuBtn)

        // Dedicated Back Button (‹ Bản đồ) shown cleanly at top-left when in ADAS 3D mode
        var backCfg = UIButton.Configuration.filled()
        backCfg.title = "Bản đồ"
        backCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 15, weight: .semibold, rounded: true)
        backCfg.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        backCfg.imagePadding = 6
        backCfg.cornerStyle = .capsule
        backCfg.baseBackgroundColor = AppTheme.accentCyan
        backCfg.baseForegroundColor = .white
        backCfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 16)
        adasBackBtn.configuration = backCfg
        adasBackBtn.translatesAutoresizingMaskIntoConstraints = false
        adasBackBtn.isHidden = true
        adasBackBtn.setContentHuggingPriority(.required, for: .horizontal)
        adasBackBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        adasBackBtn.layer.shadowColor = UIColor.black.cgColor
        adasBackBtn.layer.shadowOpacity = 0.22
        adasBackBtn.layer.shadowRadius = 8
        adasBackBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        adasBackBtn.addTarget(self, action: #selector(toggleAdasMode), for: .touchUpInside)
        view.addSubview(adasBackBtn)

        adasToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        adasToggleBtn.setContentHuggingPriority(.required, for: .horizontal)
        adasToggleBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        adasToggleBtn.layer.cornerRadius = 22
        adasToggleBtn.layer.shadowColor = UIColor.black.cgColor
        adasToggleBtn.layer.shadowOpacity = 0.18
        adasToggleBtn.layer.shadowRadius = 10
        adasToggleBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        adasToggleBtn.addTarget(self, action: #selector(toggleAdasMode), for: .touchUpInside)
        adasToggleBtn.isHidden = true
        styleAdasToggleButton()
        view.addSubview(adasToggleBtn)

        configureRailIconButton(aiCamBtn, symbol: "camera.viewfinder")
        aiCamBtn.layer.cornerRadius = 20
        aiCamBtn.clipsToBounds = true
        aiCamBtn.addTarget(self, action: #selector(toggleAiCamera), for: .touchUpInside)

        configureRailIconButton(audioBtn, symbol: "speaker.wave.2.fill")
        audioBtn.addTarget(self, action: #selector(toggleAudio), for: .touchUpInside)

        configureRailTextButton(toggle3DBtn, title: "3D")
        toggle3DBtn.addTarget(self, action: #selector(toggle3DMode), for: .touchUpInside)

        configureRailIconButton(hudMirrorBtn, symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right.fill")
        hudMirrorBtn.layer.cornerRadius = 20
        hudMirrorBtn.clipsToBounds = true
        hudMirrorBtn.isHidden = true
        hudMirrorBtn.addTarget(self, action: #selector(toggleHudMirrorMode), for: .touchUpInside)

        configureRailIconButton(zoomInBtn, symbol: "plus")
        zoomInBtn.addTarget(self, action: #selector(zoomIn), for: .touchUpInside)

        configureRailIconButton(zoomOutBtn, symbol: "minus")
        zoomOutBtn.addTarget(self, action: #selector(zoomOut), for: .touchUpInside)

        // GOFA Upper Glass Capsule Rail: [AI Camera | Audio | 3D or HUD Mirror]
        applyGlassStyling(to: gofaActionRail, cornerRadius: 23)
        let div3D = makeHairlineDivider()
        gofa3DDivider = div3D
        let divHud = makeHairlineDivider()
        divHud.isHidden = true
        gofaHudMirrorDivider = divHud
        let actionCol = UIStackView(arrangedSubviews: [
            aiCamBtn,
            makeHairlineDivider(),
            audioBtn,
            div3D,
            toggle3DBtn,
            divHud,
            hudMirrorBtn
        ])
        actionCol.translatesAutoresizingMaskIntoConstraints = false
        actionCol.axis = .vertical
        actionCol.spacing = 0
        actionCol.alignment = .fill
        gofaActionRail.contentView.addSubview(actionCol)

        // GOFA Lower Glass Capsule Rail: [+ | -]
        applyGlassStyling(to: gofaZoomRail, cornerRadius: 23)
        let zoomCol = UIStackView(arrangedSubviews: [
            zoomInBtn,
            makeHairlineDivider(),
            zoomOutBtn
        ])
        zoomCol.translatesAutoresizingMaskIntoConstraints = false
        zoomCol.axis = .vertical
        zoomCol.spacing = 0
        zoomCol.alignment = .fill
        gofaZoomRail.contentView.addSubview(zoomCol)

        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.axis = .vertical
        rightStack.spacing = 12
        rightStack.alignment = .center
        rightStack.addArrangedSubview(gofaActionRail)
        rightStack.addArrangedSubview(gofaZoomRail)
        view.addSubview(rightStack)

        // GOFA Floating Speed Camera Countdown Badge (left-aligned below guidance or menuBtn)
        gofaCameraBadge.translatesAutoresizingMaskIntoConstraints = false
        gofaCameraBadge.backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.94)
        gofaCameraBadge.layer.cornerRadius = 16
        gofaCameraBadge.layer.borderWidth = 2
        gofaCameraBadge.layer.borderColor = AppTheme.accentRed.cgColor
        gofaCameraBadge.layer.shadowColor = UIColor.black.cgColor
        gofaCameraBadge.layer.shadowOpacity = 0.25
        gofaCameraBadge.layer.shadowRadius = 8
        gofaCameraBadge.layer.shadowOffset = CGSize(width: 0, height: 3)
        gofaCameraBadge.isHidden = true
        gofaCameraBadge.alpha = 0

        let camIconBg = UIView()
        camIconBg.translatesAutoresizingMaskIntoConstraints = false
        camIconBg.backgroundColor = AppTheme.accentRed.withAlphaComponent(0.20)
        camIconBg.layer.cornerRadius = 12

        let camIcon = UIImageView(image: UIImage(systemName: "video.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)))
        camIcon.translatesAutoresizingMaskIntoConstraints = false
        camIcon.tintColor = AppTheme.accentRed
        camIcon.contentMode = .scaleAspectFit
        camIconBg.addSubview(camIcon)

        gofaCameraDistLabel.translatesAutoresizingMaskIntoConstraints = false
        gofaCameraDistLabel.font = AppleFont.monoDigits(16, weight: .heavy)
        gofaCameraDistLabel.textColor = .white
        gofaCameraDistLabel.text = "200m"
        gofaCameraDistLabel.setContentHuggingPriority(.required, for: .horizontal)
        gofaCameraDistLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        gofaCameraSubLabel.translatesAutoresizingMaskIntoConstraints = false
        gofaCameraSubLabel.font = AppleFont.sf(10.5, weight: .semibold)
        gofaCameraSubLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        gofaCameraSubLabel.text = "Camera"

        let camTextCol = UIStackView(arrangedSubviews: [gofaCameraDistLabel, gofaCameraSubLabel])
        camTextCol.translatesAutoresizingMaskIntoConstraints = false
        camTextCol.axis = .vertical
        camTextCol.spacing = 0

        gofaCameraBadge.addSubview(camIconBg)
        gofaCameraBadge.addSubview(camTextCol)
        view.addSubview(gofaCameraBadge)

        let cbNormalTop = gofaCameraBadge.topAnchor.constraint(equalTo: menuBtn.bottomAnchor, constant: 10)
        camBadgeTopNormalConstraint = cbNormalTop
        let rsNormalTop = rightStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10)
        rsNormalTop.isActive = true
        rightStackNormalTopConstraint = rsNormalTop
        let abNormalTop = adasBackBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10)
        abNormalTop.isActive = true
        adasBackTopNormalConstraint = abNormalTop

        NSLayoutConstraint.activate([
            menuBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            menuBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            menuBtn.widthAnchor.constraint(equalToConstant: 46),
            menuBtn.heightAnchor.constraint(equalToConstant: 46),

            adasToggleBtn.centerYAnchor.constraint(equalTo: menuBtn.centerYAnchor),
            adasToggleBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            adasToggleBtn.heightAnchor.constraint(equalToConstant: 42),
            adasToggleBtn.leadingAnchor.constraint(greaterThanOrEqualTo: menuBtn.trailingAnchor, constant: 10),
            adasToggleBtn.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -10),

            adasBackBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            adasBackBtn.heightAnchor.constraint(equalToConstant: 44),

            // rightStack topAnchor managed dynamically below Waze full-width nav banner
            rightStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            rightStack.widthAnchor.constraint(equalToConstant: 46),

            gofaActionRail.widthAnchor.constraint(equalToConstant: 46),
            actionCol.topAnchor.constraint(equalTo: gofaActionRail.contentView.topAnchor, constant: 2),
            actionCol.leadingAnchor.constraint(equalTo: gofaActionRail.contentView.leadingAnchor),
            actionCol.trailingAnchor.constraint(equalTo: gofaActionRail.contentView.trailingAnchor),
            actionCol.bottomAnchor.constraint(equalTo: gofaActionRail.contentView.bottomAnchor, constant: -2),

            gofaZoomRail.widthAnchor.constraint(equalToConstant: 46),
            zoomCol.topAnchor.constraint(equalTo: gofaZoomRail.contentView.topAnchor, constant: 2),
            zoomCol.leadingAnchor.constraint(equalTo: gofaZoomRail.contentView.leadingAnchor),
            zoomCol.trailingAnchor.constraint(equalTo: gofaZoomRail.contentView.trailingAnchor),
            zoomCol.bottomAnchor.constraint(equalTo: gofaZoomRail.contentView.bottomAnchor, constant: -2),

            cbNormalTop,
            gofaCameraBadge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            gofaCameraBadge.heightAnchor.constraint(equalToConstant: 44),
            camIconBg.leadingAnchor.constraint(equalTo: gofaCameraBadge.leadingAnchor, constant: 8),
            camIconBg.centerYAnchor.constraint(equalTo: gofaCameraBadge.centerYAnchor),
            camIconBg.widthAnchor.constraint(equalToConstant: 26),
            camIconBg.heightAnchor.constraint(equalToConstant: 26),
            camIcon.centerXAnchor.constraint(equalTo: camIconBg.centerXAnchor),
            camIcon.centerYAnchor.constraint(equalTo: camIconBg.centerYAnchor),
            camTextCol.leadingAnchor.constraint(equalTo: camIconBg.trailingAnchor, constant: 8),
            camTextCol.trailingAnchor.constraint(equalTo: gofaCameraBadge.trailingAnchor, constant: -12),
            camTextCol.centerYAnchor.constraint(equalTo: gofaCameraBadge.centerYAnchor)
        ])

        // Compact AI Camera PiP Preview (top-left dynamically below Menu / Guidance / Camera Badge, tap to toggle size)
        aiCameraPip.translatesAutoresizingMaskIntoConstraints = false
        aiCameraPip.isHidden = true
        aiCameraPip.alpha = 0
        aiCameraPip.onTapToggleCompact = { [weak self] in
            guard let self = self else { return }
            self.isPipCompact.toggle()
            self.updatePipDimensions(for: self.view.bounds.size)
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
        }
        view.addSubview(aiCameraPip)
        let normalTop = aiCameraPip.topAnchor.constraint(equalTo: menuBtn.bottomAnchor, constant: 10)
        pipTopNormalConstraint = normalTop
        let belowCamTop = aiCameraPip.topAnchor.constraint(equalTo: gofaCameraBadge.bottomAnchor, constant: 10)
        belowCamTop.isActive = false
        pipTopBelowCamBadgeConstraint = belowCamTop
        let pipW = aiCameraPip.widthAnchor.constraint(equalToConstant: 120)
        let pipH = aiCameraPip.heightAnchor.constraint(equalToConstant: 158)
        pipH.priority = UILayoutPriority(750)
        pipWidthConstraint = pipW
        pipHeightConstraint = pipH
        NSLayoutConstraint.activate([
            normalTop,
            aiCameraPip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            pipW,
            pipH
        ])
    }

    private func configureRailIconButton(_ btn: UIButton, symbol: String) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = .clear
        btn.tintColor = AppTheme.iconPrimary
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        btn.setImage(UIImage(systemName: symbol, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate), for: .normal)
        btn.widthAnchor.constraint(equalToConstant: 46).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    private func configureRailTextButton(_ btn: UIButton, title: String) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = .clear
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(AppTheme.textPrimary, for: .normal)
        btn.titleLabel?.font = AppleFont.rounded(14, weight: .bold)
        btn.widthAnchor.constraint(equalToConstant: 46).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    private func styleAdasToggleButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
        cfg.imagePadding = 7
        cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 15, weight: .semibold, rounded: true)
        let symCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        if isAdasMode {
            cfg.title = "Bản đồ"
            cfg.image = UIImage(systemName: "map.fill", withConfiguration: symCfg)
            cfg.baseBackgroundColor = AppTheme.accentCyan
            cfg.baseForegroundColor = .white
        } else {
            cfg.title = "ADAS 3D"
            cfg.image = UIImage(systemName: "car.rear.waves.up.fill", withConfiguration: symCfg)
            cfg.baseBackgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.92)
            cfg.baseForegroundColor = .white
        }
        adasToggleBtn.configuration = cfg
    }

    // MARK: - 4. Waze Full-Width Black Top Navigation Banner + "Sau đó" Strip + Lane Guidance
    private func setupLaneGuidanceCard() {
        laneGuidanceCard.translatesAutoresizingMaskIntoConstraints = false
        laneGuidanceCard.backgroundColor = .black
        laneGuidanceCard.layer.cornerRadius = 0
        laneGuidanceCard.layer.shadowColor = UIColor.black.cgColor
        laneGuidanceCard.layer.shadowOpacity = 0.35
        laneGuidanceCard.layer.shadowRadius = 12
        laneGuidanceCard.layer.shadowOffset = CGSize(width: 0, height: 4)
        laneGuidanceCard.isHidden = true
        laneGuidanceCard.isUserInteractionEnabled = true
        laneGuidanceCard.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showUpcomingTurnsSheet)))

        turnIconView.translatesAutoresizingMaskIntoConstraints = false
        turnIconView.tintColor = .white
        turnIconView.contentMode = .scaleAspectFit

        turnDistLabel.translatesAutoresizingMaskIntoConstraints = false
        turnDistLabel.font = AppleFont.monoDigits(25, weight: .heavy)
        turnDistLabel.textColor = .white

        turnRoadLabel.translatesAutoresizingMaskIntoConstraints = false
        turnRoadLabel.font = AppleFont.rounded(18, weight: .bold)
        turnRoadLabel.textColor = UIColor(red: 51/255, green: 204/255, blue: 255/255, alpha: 1.0) // Waze Cyan
        turnRoadLabel.lineBreakMode = .byTruncatingTail

        laneArrowsStack.translatesAutoresizingMaskIntoConstraints = false
        laneArrowsStack.axis = .horizontal
        laneArrowsStack.spacing = 12
        laneArrowsStack.alignment = .center
        laneArrowsStack.distribution = .equalCentering

        let textCol = UIStackView(arrangedSubviews: [turnDistLabel, turnRoadLabel])
        textCol.axis = .vertical
        textCol.spacing = 1
        textCol.translatesAutoresizingMaskIntoConstraints = false

        let topRow = UIStackView(arrangedSubviews: [turnIconView, textCol])
        topRow.axis = .horizontal
        topRow.spacing = 14
        topRow.alignment = .center
        topRow.translatesAutoresizingMaskIntoConstraints = false

        // Waze Secondary Strip: "Sau đó ↰"
        nextTurnStrip.translatesAutoresizingMaskIntoConstraints = false
        nextTurnStrip.backgroundColor = UIColor(red: 28/255, green: 33/255, blue: 40/255, alpha: 1.0)
        nextTurnStrip.isHidden = true

        nextTurnLabel.translatesAutoresizingMaskIntoConstraints = false
        nextTurnLabel.text = "Sau đó"
        nextTurnLabel.font = AppleFont.rounded(13.5, weight: .bold)
        nextTurnLabel.textColor = UIColor(red: 51/255, green: 204/255, blue: 255/255, alpha: 1.0)

        nextTurnIconView.translatesAutoresizingMaskIntoConstraints = false
        nextTurnIconView.tintColor = .white
        nextTurnIconView.contentMode = .scaleAspectFit

        let nextRow = UIStackView(arrangedSubviews: [nextTurnLabel, nextTurnIconView, UIView()])
        nextRow.axis = .horizontal
        nextRow.spacing = 8
        nextRow.alignment = .center
        nextRow.translatesAutoresizingMaskIntoConstraints = false
        nextTurnStrip.addSubview(nextRow)

        let mainCol = UIStackView(arrangedSubviews: [topRow, laneArrowsStack])
        mainCol.axis = .vertical
        mainCol.spacing = 8
        mainCol.translatesAutoresizingMaskIntoConstraints = false
        laneGuidanceCard.addSubview(mainCol)
        laneGuidanceCard.addSubview(nextTurnStrip)
        view.addSubview(laneGuidanceCard)

        NSLayoutConstraint.activate([
            turnIconView.widthAnchor.constraint(equalToConstant: 38),
            turnIconView.heightAnchor.constraint(equalToConstant: 38),

            laneGuidanceCard.topAnchor.constraint(equalTo: view.topAnchor),
            laneGuidanceCard.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            laneGuidanceCard.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            mainCol.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            mainCol.leadingAnchor.constraint(equalTo: laneGuidanceCard.leadingAnchor, constant: 18),
            mainCol.trailingAnchor.constraint(equalTo: laneGuidanceCard.trailingAnchor, constant: -18),
            laneArrowsStack.heightAnchor.constraint(equalToConstant: 24),

            nextTurnStrip.topAnchor.constraint(equalTo: mainCol.bottomAnchor, constant: 10),
            nextTurnStrip.leadingAnchor.constraint(equalTo: laneGuidanceCard.leadingAnchor),
            nextTurnStrip.trailingAnchor.constraint(equalTo: laneGuidanceCard.trailingAnchor),
            nextTurnStrip.bottomAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor),

            nextTurnIconView.widthAnchor.constraint(equalToConstant: 18),
            nextTurnIconView.heightAnchor.constraint(equalToConstant: 18),
            nextRow.topAnchor.constraint(equalTo: nextTurnStrip.topAnchor, constant: 6),
            nextRow.leadingAnchor.constraint(equalTo: nextTurnStrip.leadingAnchor, constant: 18),
            nextRow.trailingAnchor.constraint(equalTo: nextTurnStrip.trailingAnchor, constant: -18),
            nextRow.bottomAnchor.constraint(equalTo: nextTurnStrip.bottomAnchor, constant: -6)
        ])

        camBadgeTopBelowGuidanceConstraint = gofaCameraBadge.topAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor, constant: 10)
        camBadgeTopBelowGuidanceConstraint?.isActive = false
        pipTopBelowGuidanceConstraint = aiCameraPip.topAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor, constant: 10)
        pipTopBelowGuidanceConstraint?.isActive = false
        rightStackBelowGuidanceConstraint = rightStack.topAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor, constant: 12)
        rightStackBelowGuidanceConstraint?.isActive = false
        adasBackTopBelowGuidanceConstraint = adasBackBtn.topAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor, constant: 10)
        adasBackTopBelowGuidanceConstraint?.isActive = false
    }

    private func updatePipPositionForGuidance(animated: Bool = true) {
        let showingGuidance = !laneGuidanceCard.isHidden
        let showingCamBadge = !gofaCameraBadge.isHidden

        camBadgeTopNormalConstraint?.isActive = !showingGuidance
        camBadgeTopBelowGuidanceConstraint?.isActive = showingGuidance
        rightStackNormalTopConstraint?.isActive = !showingGuidance
        rightStackBelowGuidanceConstraint?.isActive = showingGuidance
        adasBackTopNormalConstraint?.isActive = !showingGuidance
        adasBackTopBelowGuidanceConstraint?.isActive = showingGuidance
        if !isAdasMode {
            menuBtn.isHidden = showingGuidance
        }

        if isAdasMode && showingGuidance {
            pipTopNormalConstraint?.isActive = false
            pipTopBelowCamBadgeConstraint?.isActive = false
            // Keep PiP cleanly below adasBackBtn in ADAS + Navigation mode
            pipTopBelowGuidanceConstraint?.constant = 64
            pipTopBelowGuidanceConstraint?.isActive = true
        } else {
            pipTopBelowGuidanceConstraint?.constant = 10
            pipTopNormalConstraint?.isActive = !showingGuidance && !showingCamBadge
            pipTopBelowGuidanceConstraint?.isActive = showingGuidance && !showingCamBadge
            pipTopBelowCamBadgeConstraint?.isActive = showingCamBadge
        }

        updatePipDimensions(for: view.bounds.size)
        setNeedsStatusBarAppearanceUpdate()
        if animated {
            UIView.animate(withDuration: 0.22) {
                self.view.layoutIfNeeded()
                self.syncAdasViewportInsets()
            }
        } else {
            view.layoutIfNeeded()
            syncAdasViewportInsets()
        }
    }

    private func parseTurnIntent(for instructions: String) -> (intent: TurnIntent, symbol: String) {
        let lower = instructions.lowercased()
        if lower.contains("u-turn") || lower.contains("quay đầu") {
            return (.uTurn, "arrow.uturn.left")
        } else if lower.contains("left") || lower.contains("trái") {
            return (.left, "arrow.turn.up.left")
        } else if lower.contains("right") || lower.contains("phải") {
            return (.right, "arrow.turn.up.right")
        }
        return (.straight, "arrow.up")
    }

    private func rebuildLaneArrows(for intent: TurnIntent, isMoto: Bool) {
        let snap = TelemetryStore.shared.snapshot
        let laneCount = max(2, min(4, snap.autoLaneCount))
        laneArrowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let symCfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .bold)

        for idx in 0..<laneCount {
            let symbol: String
            let isRecommended: Bool
            if idx == 0 {
                symbol = (intent == .uTurn) ? "arrow.uturn.left" : (intent == .left ? "arrow.turn.up.left" : (laneCount == 2 && !isMoto ? "arrow.up" : "arrow.up.left"))
                isRecommended = (intent == .left || intent == .uTurn) || (intent == .straight && laneCount == 2 && !isMoto)
            } else if idx == laneCount - 1 {
                symbol = (intent == .right) ? "arrow.turn.up.right" : (isMoto ? "arrow.up" : "arrow.up.right")
                isRecommended = (intent == .right) || (intent == .straight && isMoto)
            } else {
                symbol = "arrow.up"
                isRecommended = (intent == .straight && !isMoto)
            }

            let iv = UIImageView(image: UIImage(systemName: symbol, withConfiguration: symCfg))
            iv.contentMode = .scaleAspectFit
            let activeTint = isMoto ? AppTheme.accentGreen : AppTheme.accentCyan
            iv.tintColor = isRecommended ? activeTint : UIColor.white.withAlphaComponent(0.32)
            laneArrowsStack.addArrangedSubview(iv)
        }
    }

    private func updateIntersectionLaneGuidance(from route: UnifiedNavRoute) {
        let isMoto = (route.mode == .motorbike)

        // Pick first meaningful non-empty maneuver step
        let step = route.steps.first(where: { !$0.instructions.isEmpty && $0.distanceM > 15 }) ?? route.steps.last
        let instructions = step?.instructions ?? "Đi thẳng theo lộ trình"
        let distM = Int((step?.distanceM ?? route.distanceM).rounded())
        let parsed = parseTurnIntent(for: instructions)

        turnIconView.image = UIImage(systemName: parsed.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .bold))
        if distM >= 1000 {
            turnDistLabel.text = String(format: "%.1f km", Double(distM) / 1000.0)
        } else {
            turnDistLabel.text = "\(distM) m"
        }
        turnRoadLabel.text = localizeNavigationTextToVietnamese(instructions)
        rebuildLaneArrows(for: parsed.intent, isMoto: isMoto)

        laneGuidanceCard.isHidden = false
        updatePipPositionForGuidance()
    }

    // MARK: - 5. Bottom HUD (Clean — Zero "Khoảng cách tối thiểu" pill)
    private func setupBottomHud() {
        recenterBtn.translatesAutoresizingMaskIntoConstraints = false
        recenterBtn.backgroundColor = UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.88)
        recenterBtn.tintColor = .white
        recenterBtn.layer.cornerRadius = 23
        recenterBtn.layer.borderWidth = 1
        recenterBtn.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        let navImg = UIImage(systemName: "location.north.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        recenterBtn.setImage(navImg, for: .normal)
        recenterBtn.layer.shadowColor = UIColor.black.cgColor
        recenterBtn.layer.shadowOpacity = 0.25
        recenterBtn.layer.shadowRadius = 8
        recenterBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        recenterBtn.addTarget(self, action: #selector(recenterOnGPS), for: .touchUpInside)
        view.addSubview(recenterBtn)

        speedCircle.translatesAutoresizingMaskIntoConstraints = false
        speedCircle.backgroundColor = UIColor(red: 17/255, green: 24/255, blue: 39/255, alpha: 0.95)
        speedCircle.layer.cornerRadius = 35
        speedCircle.layer.borderWidth = 2
        speedCircle.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        speedCircle.layer.shadowColor = UIColor.black.cgColor
        speedCircle.layer.shadowOpacity = 0.28
        speedCircle.layer.shadowRadius = 10
        speedCircle.layer.shadowOffset = CGSize(width: 0, height: 4)

        speedNumLabel.translatesAutoresizingMaskIntoConstraints = false
        speedNumLabel.font = AppleFont.monoDigits(27, weight: .bold)
        speedNumLabel.textColor = .white
        speedNumLabel.textAlignment = .center
        speedNumLabel.text = "0"

        speedUnitLabel.translatesAutoresizingMaskIntoConstraints = false
        speedUnitLabel.font = AppleFont.sf(11, weight: .medium)
        speedUnitLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        speedUnitLabel.textAlignment = .center
        speedUnitLabel.text = "km/h"

        speedCircle.addSubview(speedNumLabel)
        speedCircle.addSubview(speedUnitLabel)
        view.addSubview(speedCircle)

        limitCircle.translatesAutoresizingMaskIntoConstraints = false
        limitCircle.backgroundColor = .white
        limitCircle.setTitle("60", for: .normal)
        limitCircle.setTitleColor(.black, for: .normal)
        limitCircle.titleLabel?.font = AppleFont.monoDigits(13.5, weight: .heavy)
        limitCircle.titleLabel?.adjustsFontSizeToFitWidth = true
        limitCircle.titleLabel?.minimumScaleFactor = 0.72
        limitCircle.layer.cornerRadius = 21
        limitCircle.layer.borderWidth = 4
        limitCircle.layer.borderColor = AppTheme.accentRed.cgColor
        limitCircle.layer.shadowColor = UIColor.black.cgColor
        limitCircle.layer.shadowOpacity = 0.22
        limitCircle.layer.shadowRadius = 6
        limitCircle.layer.shadowOffset = CGSize(width: 0, height: 2)
        limitCircle.isUserInteractionEnabled = true
        limitCircle.addTarget(self, action: #selector(cycleSpeedLimitTapped), for: .touchUpInside)
        view.addSubview(limitCircle)

        alertBtn.translatesAutoresizingMaskIntoConstraints = false
        alertBtn.backgroundColor = UIColor(red: 255/255, green: 212/255, blue: 0/255, alpha: 1.0)
        alertBtn.tintColor = .black
        alertBtn.layer.cornerRadius = 16
        let warnImg = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .semibold))?.withRenderingMode(.alwaysTemplate)
        alertBtn.setImage(warnImg, for: .normal)
        alertBtn.layer.shadowColor = UIColor.black.cgColor
        alertBtn.layer.shadowOpacity = 0.22
        alertBtn.layer.shadowRadius = 8
        alertBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        alertBtn.addTarget(self, action: #selector(reportAlertTapped), for: .touchUpInside)
        view.addSubview(alertBtn)

        NSLayoutConstraint.activate([
            speedCircle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            speedCircle.widthAnchor.constraint(equalToConstant: 70),
            speedCircle.heightAnchor.constraint(equalToConstant: 70),

            speedNumLabel.centerXAnchor.constraint(equalTo: speedCircle.centerXAnchor),
            speedNumLabel.centerYAnchor.constraint(equalTo: speedCircle.centerYAnchor, constant: -7),
            speedUnitLabel.centerXAnchor.constraint(equalTo: speedCircle.centerXAnchor),
            speedUnitLabel.topAnchor.constraint(equalTo: speedNumLabel.bottomAnchor, constant: -2),

            limitCircle.widthAnchor.constraint(equalToConstant: 42),
            limitCircle.heightAnchor.constraint(equalToConstant: 42),
            limitCircle.leadingAnchor.constraint(equalTo: speedCircle.trailingAnchor, constant: -16),
            limitCircle.topAnchor.constraint(equalTo: speedCircle.topAnchor, constant: -8),

            recenterBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            recenterBtn.bottomAnchor.constraint(equalTo: speedCircle.topAnchor, constant: -12),
            recenterBtn.widthAnchor.constraint(equalToConstant: 46),
            recenterBtn.heightAnchor.constraint(equalToConstant: 46),

            alertBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            alertBtn.widthAnchor.constraint(equalToConstant: 54),
            alertBtn.heightAnchor.constraint(equalToConstant: 54)
        ])

        // Prevent AI Camera PiP from ever colliding with recenterBtn on compact screens
        let pipNoOverlapRecenter = aiCameraPip.bottomAnchor.constraint(lessThanOrEqualTo: recenterBtn.topAnchor, constant: -10)
        pipNoOverlapRecenter.priority = UILayoutPriority(900)
        pipNoOverlapRecenter.isActive = true

        // GOFA Floating Road Name Pill (safely bounded between limitCircle and alertBtn — zero overlap/squishing)
        applyGlassStyling(to: roadNamePill, cornerRadius: 17)
        roadNamePill.layer.shadowColor = UIColor.black.cgColor
        roadNamePill.layer.shadowOpacity = 0.16
        roadNamePill.layer.shadowRadius = 8
        roadNamePill.layer.shadowOffset = CGSize(width: 0, height: 3)
        roadNamePill.isHidden = true
        roadNamePill.alpha = 0
        roadNamePill.isUserInteractionEnabled = false

        roadNameIcon.translatesAutoresizingMaskIntoConstraints = false
        roadNameIcon.image = UIImage(systemName: "road.lanes", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        roadNameIcon.tintColor = AppTheme.accentCyan
        roadNameIcon.contentMode = .scaleAspectFit
        roadNameIcon.setContentHuggingPriority(.required, for: .horizontal)
        roadNameIcon.setContentCompressionResistancePriority(.required, for: .horizontal)

        roadNameLabel.translatesAutoresizingMaskIntoConstraints = false
        roadNameLabel.font = AppleFont.rounded(13.5, weight: .bold)
        roadNameLabel.textColor = AppTheme.textPrimary
        roadNameLabel.numberOfLines = 1
        roadNameLabel.lineBreakMode = .byTruncatingTail
        roadNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        roadNamePill.contentView.addSubview(roadNameIcon)
        roadNamePill.contentView.addSubview(roadNameLabel)
        view.addSubview(roadNamePill)

        let rnBottom = roadNamePill.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -(240 + 18))
        roadNamePillBottomConstraint = rnBottom
        let rnCenterX = roadNamePill.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        rnCenterX.priority = UILayoutPriority(750)

        NSLayoutConstraint.activate([
            rnBottom,
            rnCenterX,
            roadNamePill.heightAnchor.constraint(equalToConstant: 34),
            roadNamePill.leadingAnchor.constraint(greaterThanOrEqualTo: limitCircle.trailingAnchor, constant: 10),
            roadNamePill.trailingAnchor.constraint(lessThanOrEqualTo: alertBtn.leadingAnchor, constant: -10),

            roadNameIcon.leadingAnchor.constraint(equalTo: roadNamePill.contentView.leadingAnchor, constant: 11),
            roadNameIcon.centerYAnchor.constraint(equalTo: roadNamePill.contentView.centerYAnchor),
            roadNameIcon.widthAnchor.constraint(equalToConstant: 14),
            roadNameIcon.heightAnchor.constraint(equalToConstant: 14),

            roadNameLabel.leadingAnchor.constraint(equalTo: roadNameIcon.trailingAnchor, constant: 6),
            roadNameLabel.trailingAnchor.constraint(equalTo: roadNamePill.contentView.trailingAnchor, constant: -12),
            roadNameLabel.centerYAnchor.constraint(equalTo: roadNamePill.contentView.centerYAnchor)
        ])
    }

    // MARK: - 6. Bottom Sheet (Waze 3-Detent: Collapsed Search Bar / Medium / Full Recents)
    private func setupBottomSheet() {
        sheetBackdropView.translatesAutoresizingMaskIntoConstraints = false
        sheetBackdropView.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        sheetBackdropView.alpha = 0
        sheetBackdropView.isUserInteractionEnabled = false
        sheetBackdropView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissExpandedSheet)))
        view.addSubview(sheetBackdropView)

        bottomSheet.translatesAutoresizingMaskIntoConstraints = false
        bottomSheet.backgroundColor = .clear
        bottomSheet.layer.shadowColor = UIColor.black.cgColor
        bottomSheet.layer.shadowOpacity = 0.22
        bottomSheet.layer.shadowRadius = 18
        bottomSheet.layer.shadowOffset = CGSize(width: 0, height: -5)
        view.addSubview(bottomSheet)

        sheetClipContainer.translatesAutoresizingMaskIntoConstraints = false
        sheetClipContainer.backgroundColor = AppTheme.sheetBg
        sheetClipContainer.layer.cornerRadius = 26
        sheetClipContainer.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        sheetClipContainer.clipsToBounds = true
        bottomSheet.addSubview(sheetClipContainer)

        let handleTapArea = UIView()
        handleTapArea.translatesAutoresizingMaskIntoConstraints = false
        handleTapArea.backgroundColor = .clear
        handleTapArea.tag = 910
        handleTapArea.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleBottomSheetDetent)))
        sheetClipContainer.addSubview(handleTapArea)

        let handle = UIView()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.backgroundColor = AppTheme.textSecondary.withAlphaComponent(0.45)
        handle.layer.cornerRadius = 2.25
        handleTapArea.addSubview(handle)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleBottomSheetPan(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = self
        sheetPanGesture = pan
        bottomSheet.addGestureRecognizer(pan)

        searchBarContainer.translatesAutoresizingMaskIntoConstraints = false
        searchBarContainer.backgroundColor = AppTheme.subtleBg
        searchBarContainer.layer.cornerRadius = 23
        searchBarContainer.clipsToBounds = true

        searchTriggerBtn.translatesAutoresizingMaskIntoConstraints = false
        searchTriggerBtn.backgroundColor = .clear
        searchTriggerBtn.addTarget(self, action: #selector(openSearch), for: .touchUpInside)

        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.tintColor = AppTheme.textSecondary
        searchIcon.isUserInteractionEnabled = false

        searchPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        searchPlaceholderLabel.text = "Bạn muốn đi đâu?"
        searchPlaceholderLabel.font = AppleFont.sf(16, weight: .medium)
        searchPlaceholderLabel.textColor = AppTheme.textSecondary
        searchPlaceholderLabel.isUserInteractionEnabled = false

        voiceSearchBtn.translatesAutoresizingMaskIntoConstraints = false
        let micCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        voiceSearchBtn.setImage(UIImage(systemName: "mic.fill", withConfiguration: micCfg), for: .normal)
        voiceSearchBtn.tintColor = AppTheme.textSecondary
        voiceSearchBtn.addTarget(self, action: #selector(voiceSearchTapped), for: .touchUpInside)

        searchTriggerBtn.addSubview(searchIcon)
        searchTriggerBtn.addSubview(searchPlaceholderLabel)
        searchBarContainer.addSubview(searchTriggerBtn)
        searchBarContainer.addSubview(voiceSearchBtn)

        routeBanner.translatesAutoresizingMaskIntoConstraints = false
        routeBanner.backgroundColor = AppTheme.routeBannerBg
        routeBanner.layer.cornerRadius = 18
        routeBanner.layer.borderWidth = 1
        routeBanner.layer.borderColor = AppTheme.border.withAlphaComponent(0.65).cgColor
        routeBanner.clipsToBounds = true
        routeBanner.isHidden = true

        routeTextContainer.translatesAutoresizingMaskIntoConstraints = false
        routeTextContainer.clipsToBounds = true
        routeTextContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        routeTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        routeTitleLabel.font = AppleFont.sf(15, weight: .bold)
        routeTitleLabel.textColor = AppTheme.textPrimary
        routeTitleLabel.numberOfLines = 1
        routeTitleLabel.lineBreakMode = .byClipping
        routeTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        routeSubLabel.translatesAutoresizingMaskIntoConstraints = false
        routeSubLabel.font = AppleFont.sf(12.5, weight: .medium)
        routeSubLabel.textColor = AppTheme.textSecondary
        routeSubLabel.numberOfLines = 1
        routeSubLabel.lineBreakMode = .byClipping
        routeSubLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        routeTextContainer.addSubview(routeTitleLabel)
        routeTextContainer.addSubview(routeSubLabel)

        var navCfg = UIButton.Configuration.filled()
        navCfg.title = "Đi ngay"
        navCfg.titleLineBreakMode = .byClipping
        navCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13.5, weight: .bold, rounded: true)
        navCfg.cornerStyle = .capsule
        navCfg.baseBackgroundColor = UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1.0)
        navCfg.baseForegroundColor = .white
        navCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 13, bottom: 6, trailing: 13)
        routeWazeBtn.configuration = navCfg
        routeWazeBtn.translatesAutoresizingMaskIntoConstraints = false
        routeWazeBtn.setContentHuggingPriority(.required, for: .horizontal)
        routeWazeBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        routeWazeBtn.addTarget(self, action: #selector(toggleInAppNavigation), for: .touchUpInside)

        routeClearBtn.translatesAutoresizingMaskIntoConstraints = false
        routeClearBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        routeClearBtn.tintColor = AppTheme.textSecondary
        routeClearBtn.setContentHuggingPriority(.required, for: .horizontal)
        routeClearBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        routeClearBtn.addTarget(self, action: #selector(clearActiveRoute), for: .touchUpInside)

        routeModeDivider.translatesAutoresizingMaskIntoConstraints = false
        routeModeDivider.backgroundColor = AppTheme.border.withAlphaComponent(0.45)

        carModeBtn.translatesAutoresizingMaskIntoConstraints = false
        carModeBtn.addTarget(self, action: #selector(selectCarMode), for: .touchUpInside)
        motorbikeModeBtn.translatesAutoresizingMaskIntoConstraints = false
        motorbikeModeBtn.addTarget(self, action: #selector(selectMotorbikeMode), for: .touchUpInside)
        styleVehicleModeButtons()

        avoidRouteBtn.translatesAutoresizingMaskIntoConstraints = false
        avoidRouteBtn.addTarget(self, action: #selector(openAvoidOptionsSheet), for: .touchUpInside)
        styleAvoidRouteButton()

        routeModeRow.translatesAutoresizingMaskIntoConstraints = false
        routeModeRow.axis = .horizontal
        routeModeRow.spacing = 6
        routeModeRow.distribution = .fillEqually
        routeModeRow.addArrangedSubview(carModeBtn)
        routeModeRow.addArrangedSubview(motorbikeModeBtn)
        routeModeRow.addArrangedSubview(avoidRouteBtn)

        func configureNavUtilityBtn(_ btn: UIButton, title: String, symbol: String, tint: UIColor) {
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.titleLineBreakMode = .byClipping
            cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 12.5, weight: .bold, rounded: true)
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold))
            cfg.imagePadding = 6
            cfg.cornerStyle = .capsule
            cfg.baseBackgroundColor = AppTheme.subtleBg
            cfg.baseForegroundColor = tint
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            btn.configuration = cfg
            btn.layer.cornerRadius = 17
        }
        configureNavUtilityBtn(alongRouteBtn, title: "Dọc tuyến", symbol: "fuelpump.fill", tint: AppTheme.accentCyan)
        alongRouteBtn.addTarget(self, action: #selector(openAlongRouteStopsMenu), for: .touchUpInside)
        configureNavUtilityBtn(shareEtaBtn, title: "Chia sẻ ETA", symbol: "square.and.arrow.up", tint: AppTheme.accentGreen)
        shareEtaBtn.addTarget(self, action: #selector(shareCurrentEta), for: .touchUpInside)

        navActionsRow.translatesAutoresizingMaskIntoConstraints = false
        navActionsRow.axis = .horizontal
        navActionsRow.spacing = 8
        navActionsRow.distribution = .fillEqually
        navActionsRow.isHidden = true
        navActionsRow.addArrangedSubview(alongRouteBtn)
        navActionsRow.addArrangedSubview(shareEtaBtn)

        altRoutesStack.translatesAutoresizingMaskIntoConstraints = false
        altRoutesStack.axis = .horizontal
        altRoutesStack.spacing = 6
        altRoutesStack.distribution = .fillEqually
        altRoutesStack.isHidden = true

        routeBanner.addSubview(routeTextContainer)
        routeBanner.addSubview(routeWazeBtn)
        routeBanner.addSubview(routeClearBtn)
        routeBanner.addSubview(routeModeDivider)
        routeBanner.addSubview(routeModeRow)
        routeBanner.addSubview(navActionsRow)
        routeBanner.addSubview(altRoutesStack)

        configureChip(homeChip, title: "Nhà", symbol: "house.fill", iconColor: UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1))
        homeChip.addTarget(self, action: #selector(goHomeTapped), for: .touchUpInside)
        homeChip.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(editHomeLongPress(_:))))

        configureChip(workChip, title: "Cơ quan", symbol: "briefcase.fill", iconColor: UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1))
        workChip.addTarget(self, action: #selector(goWorkTapped), for: .touchUpInside)
        workChip.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(editWorkLongPress(_:))))

        configureChip(addChip, title: "Yêu thích", symbol: "star.fill", iconColor: UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1))
        addChip.addTarget(self, action: #selector(openSavedPlacesSheet), for: .touchUpInside)

        chipRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        [homeChip, workChip, addChip].forEach { chipRow.addArrangedSubview($0) }
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        chipRow.axis = .horizontal
        chipRow.spacing = 8
        chipRow.distribution = .fillEqually

        let sheetStack = UIStackView(arrangedSubviews: [searchBarContainer, routeBanner, chipRow])
        sheetStack.translatesAutoresizingMaskIntoConstraints = false
        sheetStack.axis = .vertical
        sheetStack.spacing = 12
        sheetStack.setContentCompressionResistancePriority(.required, for: .vertical)
        sheetStack.setContentHuggingPriority(.required, for: .vertical)
        sheetClipContainer.addSubview(sheetStack)

        // Waze-style "Gần đây" recent destinations section below shortcuts
        recentSectionContainer.translatesAutoresizingMaskIntoConstraints = false
        recentSectionContainer.backgroundColor = .clear
        sheetClipContainer.addSubview(recentSectionContainer)

        recentHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        recentHeaderLabel.text = "Gần đây"
        recentHeaderLabel.font = AppleFont.sf(14, weight: .medium)
        recentHeaderLabel.textColor = AppTheme.textSecondary
        recentSectionContainer.addSubview(recentHeaderLabel)

        recentTableView.translatesAutoresizingMaskIntoConstraints = false
        recentTableView.backgroundColor = .clear
        recentTableView.separatorStyle = .singleLine
        recentTableView.separatorColor = AppTheme.border.withAlphaComponent(0.55)
        recentTableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
        recentTableView.rowHeight = UITableView.automaticDimension
        recentTableView.estimatedRowHeight = 72
        recentTableView.showsVerticalScrollIndicator = false
        recentTableView.keyboardDismissMode = .onDrag
        recentTableView.tableFooterView = UIView()
        recentTableView.dataSource = self
        recentTableView.delegate = self
        recentTableView.register(WazeRecentPlaceCell.self, forCellReuseIdentifier: WazeRecentPlaceCell.reuseId)
        recentSectionContainer.addSubview(recentTableView)

        let initialHeight: CGFloat = 240
        let bsHeight = bottomSheet.heightAnchor.constraint(equalToConstant: initialHeight)
        bottomSheetHeightConstraint = bsHeight

        let scBottom = speedCircle.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -(initialHeight + 14))
        speedCircleBottomConstraint = scBottom
        let abBottom = alertBtn.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -(initialHeight + 16))
        alertBtnBottomConstraint = abBottom

        let rbHeight = routeBanner.heightAnchor.constraint(equalToConstant: 104)
        rbHeight.priority = .required
        routeBannerHeightConstraint = rbHeight

        NSLayoutConstraint.activate([
            sheetBackdropView.topAnchor.constraint(equalTo: view.topAnchor),
            sheetBackdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sheetBackdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sheetBackdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            scBottom,
            abBottom,

            bottomSheet.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomSheet.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomSheet.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bsHeight,

            sheetClipContainer.topAnchor.constraint(equalTo: bottomSheet.topAnchor),
            sheetClipContainer.leadingAnchor.constraint(equalTo: bottomSheet.leadingAnchor),
            sheetClipContainer.trailingAnchor.constraint(equalTo: bottomSheet.trailingAnchor),
            sheetClipContainer.bottomAnchor.constraint(equalTo: bottomSheet.bottomAnchor),

            handleTapArea.topAnchor.constraint(equalTo: sheetClipContainer.topAnchor),
            handleTapArea.leadingAnchor.constraint(equalTo: sheetClipContainer.leadingAnchor),
            handleTapArea.trailingAnchor.constraint(equalTo: sheetClipContainer.trailingAnchor),
            handleTapArea.heightAnchor.constraint(equalToConstant: 22),

            handle.centerYAnchor.constraint(equalTo: handleTapArea.centerYAnchor),
            handle.centerXAnchor.constraint(equalTo: handleTapArea.centerXAnchor),
            handle.widthAnchor.constraint(equalToConstant: 40),
            handle.heightAnchor.constraint(equalToConstant: 4.5),

            searchBarContainer.heightAnchor.constraint(equalToConstant: 46),
            searchTriggerBtn.topAnchor.constraint(equalTo: searchBarContainer.topAnchor),
            searchTriggerBtn.bottomAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            searchTriggerBtn.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor),
            searchTriggerBtn.trailingAnchor.constraint(equalTo: voiceSearchBtn.leadingAnchor, constant: -2),

            searchIcon.leadingAnchor.constraint(equalTo: searchTriggerBtn.leadingAnchor, constant: 16),
            searchIcon.centerYAnchor.constraint(equalTo: searchTriggerBtn.centerYAnchor),
            searchPlaceholderLabel.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchPlaceholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: searchTriggerBtn.trailingAnchor, constant: -4),
            searchPlaceholderLabel.centerYAnchor.constraint(equalTo: searchTriggerBtn.centerYAnchor),

            voiceSearchBtn.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor, constant: -6),
            voiceSearchBtn.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),
            voiceSearchBtn.widthAnchor.constraint(equalToConstant: 40),
            voiceSearchBtn.heightAnchor.constraint(equalToConstant: 40),

            rbHeight,
            routeTextContainer.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 13),
            routeTextContainer.topAnchor.constraint(equalTo: routeBanner.topAnchor, constant: 9),
            routeTextContainer.trailingAnchor.constraint(equalTo: routeWazeBtn.leadingAnchor, constant: -8),
            routeTextContainer.heightAnchor.constraint(equalToConstant: 38),

            routeTitleLabel.leadingAnchor.constraint(equalTo: routeTextContainer.leadingAnchor),
            routeTitleLabel.topAnchor.constraint(equalTo: routeTextContainer.topAnchor),
            routeTitleLabel.trailingAnchor.constraint(equalTo: routeTextContainer.trailingAnchor),

            routeSubLabel.leadingAnchor.constraint(equalTo: routeTextContainer.leadingAnchor),
            routeSubLabel.topAnchor.constraint(equalTo: routeTitleLabel.bottomAnchor, constant: 2),
            routeSubLabel.trailingAnchor.constraint(equalTo: routeTextContainer.trailingAnchor),

            routeClearBtn.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -10),
            routeClearBtn.centerYAnchor.constraint(equalTo: routeTextContainer.centerYAnchor),
            routeClearBtn.widthAnchor.constraint(equalToConstant: 28),
            routeClearBtn.heightAnchor.constraint(equalToConstant: 28),

            routeWazeBtn.trailingAnchor.constraint(equalTo: routeClearBtn.leadingAnchor, constant: -6),
            routeWazeBtn.centerYAnchor.constraint(equalTo: routeTextContainer.centerYAnchor),
            routeWazeBtn.heightAnchor.constraint(equalToConstant: 32),

            routeModeDivider.topAnchor.constraint(equalTo: routeBanner.topAnchor, constant: 54),
            routeModeDivider.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 12),
            routeModeDivider.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -12),
            routeModeDivider.heightAnchor.constraint(equalToConstant: 1),

            routeModeRow.topAnchor.constraint(equalTo: routeModeDivider.bottomAnchor, constant: 7),
            routeModeRow.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 12),
            routeModeRow.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -12),
            routeModeRow.heightAnchor.constraint(equalToConstant: 34),

            navActionsRow.topAnchor.constraint(equalTo: routeModeDivider.bottomAnchor, constant: 7),
            navActionsRow.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 12),
            navActionsRow.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -12),
            navActionsRow.heightAnchor.constraint(equalToConstant: 34),

            altRoutesStack.topAnchor.constraint(equalTo: routeModeRow.bottomAnchor, constant: 6),
            altRoutesStack.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 12),
            altRoutesStack.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -12),
            altRoutesStack.heightAnchor.constraint(equalToConstant: 26),

            chipRow.heightAnchor.constraint(equalToConstant: 44),

            sheetStack.topAnchor.constraint(equalTo: handleTapArea.bottomAnchor, constant: 2),
            sheetStack.leadingAnchor.constraint(equalTo: sheetClipContainer.leadingAnchor, constant: 16),
            sheetStack.trailingAnchor.constraint(equalTo: sheetClipContainer.trailingAnchor, constant: -16),

            recentSectionContainer.topAnchor.constraint(equalTo: sheetStack.bottomAnchor, constant: 14),
            recentSectionContainer.leadingAnchor.constraint(equalTo: sheetClipContainer.leadingAnchor),
            recentSectionContainer.trailingAnchor.constraint(equalTo: sheetClipContainer.trailingAnchor),

            recentHeaderLabel.topAnchor.constraint(equalTo: recentSectionContainer.topAnchor),
            recentHeaderLabel.leadingAnchor.constraint(equalTo: recentSectionContainer.leadingAnchor, constant: 18),
            recentHeaderLabel.trailingAnchor.constraint(equalTo: recentSectionContainer.trailingAnchor, constant: -18),

            recentTableView.topAnchor.constraint(equalTo: recentHeaderLabel.bottomAnchor, constant: 6),
            recentTableView.leadingAnchor.constraint(equalTo: recentSectionContainer.leadingAnchor),
            recentTableView.trailingAnchor.constraint(equalTo: recentSectionContainer.trailingAnchor),
            recentTableView.bottomAnchor.constraint(equalTo: recentSectionContainer.bottomAnchor)
        ])
        // Lower priority so collapsing the sheet clips below searchTriggerBtn instead of crushing sheetStack
        let recBottom = recentSectionContainer.bottomAnchor.constraint(equalTo: sheetClipContainer.bottomAnchor)
        recBottom.priority = UILayoutPriority(250)
        recBottom.isActive = true
    }

    private func configureChip(_ btn: UIButton, title: String, symbol: String, iconColor: UIColor) {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 14, weight: .semibold, rounded: false)
        cfg.baseForegroundColor = AppTheme.textPrimary
        let symCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        cfg.image = UIImage(systemName: symbol, withConfiguration: symCfg)?.withTintColor(iconColor, renderingMode: .alwaysOriginal)
        cfg.imagePadding = 5
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        btn.configuration = cfg
        btn.backgroundColor = AppTheme.cardBg
        btn.layer.cornerRadius = 14
        btn.layer.borderWidth = 1
        btn.layer.borderColor = AppTheme.border.cgColor
    }

    // MARK: - 7. Slide-Out Menu Drawer (100% Apple SF Pro)
    private func setupDrawer() {
        drawerBackdrop.translatesAutoresizingMaskIntoConstraints = false
        drawerBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        drawerBackdrop.alpha = 0
        drawerBackdrop.isHidden = true
        drawerBackdrop.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeDrawer)))
        view.addSubview(drawerBackdrop)

        drawerPanel.translatesAutoresizingMaskIntoConstraints = false
        drawerPanel.backgroundColor = AppTheme.sheetBg
        drawerPanel.layer.cornerRadius = 24
        drawerPanel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        drawerPanel.layer.shadowColor = UIColor.black.cgColor
        drawerPanel.layer.shadowOpacity = 0.25
        drawerPanel.layer.shadowRadius = 18
        view.addSubview(drawerPanel)

        let logoImgView = UIImageView(image: UIImage(named: "AppLogoHeader"))
        logoImgView.translatesAutoresizingMaskIntoConstraints = false
        logoImgView.contentMode = .scaleAspectFill
        logoImgView.layer.cornerRadius = 11
        logoImgView.clipsToBounds = true
        NSLayoutConstraint.activate([
            logoImgView.widthAnchor.constraint(equalToConstant: 40),
            logoImgView.heightAnchor.constraint(equalToConstant: 40)
        ])

        let titleLbl = UILabel()
        titleLbl.text = "LaneView"
        titleLbl.font = AppleFont.rounded(21, weight: .bold)
        titleLbl.textColor = AppTheme.textPrimary

        let proBadge = UILabel()
        proBadge.text = " PRO "
        proBadge.font = AppleFont.rounded(11, weight: .heavy)
        proBadge.textColor = .white
        proBadge.backgroundColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1.0)
        proBadge.layer.cornerRadius = 6
        proBadge.clipsToBounds = true
        proBadge.setContentHuggingPriority(.required, for: .horizontal)

        let nameRow = UIStackView(arrangedSubviews: [titleLbl, proBadge, UIView()])
        nameRow.axis = .horizontal
        nameRow.alignment = .center
        nameRow.spacing = 6

        let brandHeaderRow = UIStackView(arrangedSubviews: [logoImgView, nameRow])
        brandHeaderRow.axis = .horizontal
        brandHeaderRow.alignment = .center
        brandHeaderRow.spacing = 12

        // Waze Top Drawer Bar: "Cài đặt nhanh" pill + Circular X Close button
        let quickPill = UIButton(type: .system)
        var qpCfg = UIButton.Configuration.filled()
        qpCfg.title = "Cài đặt nhanh"
        qpCfg.image = UIImage(systemName: "slider.horizontal.3", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        qpCfg.imagePadding = 6
        qpCfg.cornerStyle = .capsule
        qpCfg.baseBackgroundColor = AppTheme.subtleBg
        qpCfg.baseForegroundColor = AppTheme.textPrimary
        qpCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13, weight: .semibold, rounded: true)
        qpCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 14)
        quickPill.configuration = qpCfg
        quickPill.isUserInteractionEnabled = false

        let drawerCloseBtn = UIButton(type: .system)
        drawerCloseBtn.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)), for: .normal)
        drawerCloseBtn.tintColor = AppTheme.textPrimary
        drawerCloseBtn.backgroundColor = AppTheme.subtleBg
        drawerCloseBtn.layer.cornerRadius = 18
        drawerCloseBtn.widthAnchor.constraint(equalToConstant: 36).isActive = true
        drawerCloseBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
        drawerCloseBtn.addTarget(self, action: #selector(closeDrawer), for: .touchUpInside)

        let drawerTopBar = UIStackView(arrangedSubviews: [quickPill, UIView(), drawerCloseBtn])
        drawerTopBar.axis = .horizontal
        drawerTopBar.alignment = .center

        drawerGpsLabel.text = "Đang khóa GPS…"
        drawerGpsLabel.font = AppleFont.sf(12.5, weight: .semibold)
        drawerGpsLabel.textColor = AppTheme.accentGreen

        let themeTitle = UILabel()
        themeTitle.text = "Giao diện Sáng / Tối"
        themeTitle.font = AppleFont.sf(14, weight: .semibold)
        themeTitle.textColor = AppTheme.textPrimary
        drawerThemeControl.selectedSegmentIndex = AppTheme.mode.rawValue
        drawerThemeControl.setTitleTextAttributes([.font: AppleFont.sf(13, weight: .medium)], for: .normal)
        drawerThemeControl.addTarget(self, action: #selector(themeChanged), for: .valueChanged)

        let vehicleTitle = UILabel()
        vehicleTitle.text = "Xe & khoảng cách camera"
        vehicleTitle.font = AppleFont.sf(14, weight: .semibold)
        vehicleTitle.textColor = AppTheme.textPrimary

        styleDrawerVehicleButton()
        drawerVehicleBtn.addTarget(self, action: #selector(openVehiclePicker), for: .touchUpInside)

        func makeSwitchRow(title: String, sw: UISwitch, tint: UIColor, isOn: Bool, action: Selector) -> UIStackView {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            let lbl = UILabel()
            lbl.text = title
            lbl.font = AppleFont.sf(14, weight: .medium)
            lbl.textColor = AppTheme.textPrimary
            lbl.numberOfLines = 1
            lbl.adjustsFontSizeToFitWidth = true
            lbl.minimumScaleFactor = 0.85
            sw.onTintColor = tint
            sw.isOn = isOn
            sw.addTarget(self, action: action, for: .valueChanged)
            row.addArrangedSubview(lbl)
            row.addArrangedSubview(sw)
            return row
        }

        let aiRow = makeSwitchRow(title: "AI Camera (Xe & Biển báo)", sw: drawerAiSwitch, tint: AppTheme.accentGreen, isOn: false, action: #selector(toggleAiCamera))
        let laneMarkRow = makeSwitchRow(title: "Làn đường & Cầu vượt OSM", sw: drawerLaneMarkingsSwitch, tint: AppTheme.accentCyan, isOn: AppTheme.showLaneMarkings, action: #selector(toggleLaneMarkingsOverlay))
        let poisRow = makeSwitchRow(title: "Địa điểm bản đồ (POI)", sw: drawerPoisSwitch, tint: AppTheme.accentCyan, isOn: AppTheme.showDrivingPOIs, action: #selector(toggleDrivingPois))
        let trafficRow = makeSwitchRow(title: "Mật độ giao thông Apple", sw: drawerTrafficSwitch, tint: AppTheme.accentCyan, isOn: AppTheme.showTraffic, action: #selector(toggleTrafficOverlay))
        let liveRow = makeSwitchRow(title: "Dynamic Island", sw: drawerLiveSwitch, tint: AppTheme.accentCyan, isOn: false, action: #selector(toggleLiveActivity))
        let tollsRow = makeSwitchRow(title: "Tránh trạm thu phí", sw: drawerAvoidTollsSwitch, tint: UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 1), isOn: AppTheme.avoidTolls, action: #selector(toggleAvoidTolls))
        let highwaysRow = makeSwitchRow(title: "Tránh đường cao tốc", sw: drawerAvoidHighwaysSwitch, tint: UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 1), isOn: AppTheme.avoidHighways, action: #selector(toggleAvoidHighways))

        // Compact Trip Telemetry Summary Card (Distance, Max Speed, Avg Speed, Drive Time + Reset)
        let tripCard = UIView()
        tripCard.translatesAutoresizingMaskIntoConstraints = false
        tripCard.backgroundColor = AppTheme.subtleBg
        tripCard.layer.cornerRadius = 14
        tripCard.layer.borderWidth = 1
        tripCard.layer.borderColor = AppTheme.border.withAlphaComponent(0.55).cgColor

        let tripHeaderLbl = UILabel()
        tripHeaderLbl.text = "Hành trình hiện tại"
        tripHeaderLbl.font = AppleFont.rounded(13, weight: .bold)
        tripHeaderLbl.textColor = AppTheme.textPrimary

        let tripResetBtn = UIButton(type: .system)
        tripResetBtn.setTitle("Đặt lại", for: .normal)
        tripResetBtn.titleLabel?.font = AppleFont.sf(12, weight: .semibold)
        tripResetBtn.tintColor = AppTheme.accentCyan
        tripResetBtn.addTarget(self, action: #selector(resetTripStatsTapped), for: .touchUpInside)

        let tripTopRow = UIStackView(arrangedSubviews: [tripHeaderLbl, UIView(), tripResetBtn])
        tripTopRow.axis = .horizontal
        tripTopRow.alignment = .center

        func makeTripMetricCell(valueLabel: UILabel, title: String, initialValue: String) -> UIStackView {
            valueLabel.text = initialValue
            valueLabel.font = AppleFont.monoDigits(14.5, weight: .bold)
            valueLabel.textColor = AppTheme.textPrimary
            valueLabel.adjustsFontSizeToFitWidth = true
            valueLabel.minimumScaleFactor = 0.78

            let cap = UILabel()
            cap.text = title
            cap.font = AppleFont.sf(11, weight: .medium)
            cap.textColor = AppTheme.textSecondary

            let col = UIStackView(arrangedSubviews: [valueLabel, cap])
            col.axis = .vertical
            col.spacing = 1
            col.alignment = .leading
            return col
        }

        let mRow1 = UIStackView(arrangedSubviews: [
            makeTripMetricCell(valueLabel: tripDistValueLabel, title: "Quãng đường", initialValue: "0.0 km"),
            makeTripMetricCell(valueLabel: tripDurationValueLabel, title: "Thời gian lái", initialValue: "0 phút")
        ])
        mRow1.axis = .horizontal
        mRow1.distribution = .fillEqually
        mRow1.spacing = 8

        let mRow2 = UIStackView(arrangedSubviews: [
            makeTripMetricCell(valueLabel: tripMaxSpeedValueLabel, title: "Tốc độ tối đa", initialValue: "0 km/h"),
            makeTripMetricCell(valueLabel: tripAvgSpeedValueLabel, title: "Tốc độ TB", initialValue: "0 km/h")
        ])
        mRow2.axis = .horizontal
        mRow2.distribution = .fillEqually
        mRow2.spacing = 8

        let tripInnerStack = UIStackView(arrangedSubviews: [tripTopRow, mRow1, mRow2])
        tripInnerStack.translatesAutoresizingMaskIntoConstraints = false
        tripInnerStack.axis = .vertical
        tripInnerStack.spacing = 8
        tripCard.addSubview(tripInnerStack)
        NSLayoutConstraint.activate([
            tripInnerStack.topAnchor.constraint(equalTo: tripCard.topAnchor, constant: 10),
            tripInnerStack.leadingAnchor.constraint(equalTo: tripCard.leadingAnchor, constant: 12),
            tripInnerStack.trailingAnchor.constraint(equalTo: tripCard.trailingAnchor, constant: -12),
            tripInnerStack.bottomAnchor.constraint(equalTo: tripCard.bottomAnchor, constant: -10)
        ])

        let camDistTitle = UILabel()
        camDistTitle.text = "Cảnh báo camera trước"
        camDistTitle.font = AppleFont.sf(14, weight: .semibold)
        camDistTitle.textColor = AppTheme.textPrimary
        let camPresetIdx = [300, 500, 800].firstIndex(of: AppTheme.cameraAlertMeters) ?? 1
        drawerCamDistControl.selectedSegmentIndex = camPresetIdx
        drawerCamDistControl.setTitleTextAttributes([.font: AppleFont.sf(13, weight: .medium)], for: .normal)
        drawerCamDistControl.addTarget(self, action: #selector(cameraAlertDistanceChanged), for: .valueChanged)

        let adasMenuBtn = UIButton(type: .system)
        var adasCfg = UIButton.Configuration.filled()
        adasCfg.title = "Mở ADAS 3D LaneView"
        adasCfg.titleLineBreakMode = .byTruncatingTail
        adasCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 15, weight: .semibold, rounded: true)
        adasCfg.image = UIImage(systemName: "car.rear.waves.up.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        adasCfg.imagePadding = 8
        adasCfg.baseBackgroundColor = UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1.0)
        adasCfg.baseForegroundColor = .white
        adasCfg.cornerStyle = .large
        adasMenuBtn.configuration = adasCfg
        adasMenuBtn.addTarget(self, action: #selector(openAdasFromMenu), for: .touchUpInside)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        drawerPanel.addSubview(scroll)

        // Saved Places & Favorites button (Nhà, Cơ quan, Yêu thích)
        let savedPlacesBtn = UIButton(type: .system)
        var spCfg = UIButton.Configuration.filled()
        spCfg.title = "Địa điểm đã lưu"
        spCfg.subtitle = "Nhà, Cơ quan & Yêu thích"
        spCfg.image = UIImage(systemName: "star.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        spCfg.imagePadding = 10
        spCfg.baseBackgroundColor = AppTheme.subtleBg
        spCfg.baseForegroundColor = AppTheme.textPrimary
        spCfg.cornerStyle = .large
        spCfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
        spCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 14.5, weight: .semibold, rounded: false)
        spCfg.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = AppleFont.sf(12, weight: .regular)
            out.foregroundColor = AppTheme.textSecondary
            return out
        }
        savedPlacesBtn.configuration = spCfg
        savedPlacesBtn.contentHorizontalAlignment = .leading
        savedPlacesBtn.addTarget(self, action: #selector(openSavedPlacesFromMenu), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [drawerTopBar, brandHeaderRow, drawerGpsLabel, tripCard, savedPlacesBtn, themeTitle, drawerThemeControl, camDistTitle, drawerCamDistControl, vehicleTitle, drawerVehicleBtn, tollsRow, highwaysRow, aiRow, laneMarkRow, poisRow, trafficRow, liveRow, adasMenuBtn])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(4, after: brandHeaderRow)
        stack.setCustomSpacing(12, after: drawerGpsLabel)
        stack.setCustomSpacing(12, after: tripCard)
        stack.setCustomSpacing(14, after: savedPlacesBtn)
        stack.setCustomSpacing(7, after: themeTitle)
        stack.setCustomSpacing(7, after: camDistTitle)
        stack.setCustomSpacing(7, after: vehicleTitle)
        stack.setCustomSpacing(16, after: liveRow)
        scroll.addSubview(stack)

        let leading = drawerPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -310)
        drawerLeadingConstraint = leading

        NSLayoutConstraint.activate([
            drawerBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            drawerBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drawerBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            drawerBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            leading,
            drawerPanel.topAnchor.constraint(equalTo: view.topAnchor),
            drawerPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            drawerPanel.widthAnchor.constraint(equalToConstant: 296),

            scroll.topAnchor.constraint(equalTo: drawerPanel.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: drawerPanel.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: drawerPanel.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: drawerPanel.safeAreaLayoutGuide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            drawerVehicleBtn.heightAnchor.constraint(equalToConstant: 42),
            adasMenuBtn.heightAnchor.constraint(equalToConstant: 46)
        ])
    }

    // MARK: - Telemetry & Silky-Smooth Interpolated Navigation Tracking
    private func refreshTelemetryUI() {
        let snap = TelemetryStore.shared.snapshot
        let speed = snap.speedKmh ?? 0
        let limit = snap.speedLimitKmh
        let overspeed = speed > limit && speed > 0

        if speed != lastDisplayedSpeed {
            lastDisplayedSpeed = speed
            speedNumLabel.text = "\(speed)"
        }
        if limit != lastDisplayedLimit {
            lastDisplayedLimit = limit
            limitCircle.setTitle("\(limit)", for: .normal)
        }
        if overspeed != lastDisplayedOverspeed {
            lastDisplayedOverspeed = overspeed
            speedNumLabel.textColor = overspeed ? AppTheme.accentRed : .white
            speedCircle.layer.borderColor = overspeed
                ? AppTheme.accentRed.cgColor
                : UIColor.white.withAlphaComponent(0.18).cgColor
            speedCircle.layer.borderWidth = overspeed ? 3.5 : 2.0
        }

        // Overspeed alert: gentle chime every 6s + Vietnamese voice warning every 16s if > limit + 3
        if overspeed && !isAudioMuted {
            let now = Date()
            if now.timeIntervalSince(lastOverspeedBeepTime) >= 6.0 {
                lastOverspeedBeepTime = now
                AudioServicesPlaySystemSound(1052)
            }
            if speed >= limit + 4 && now.timeIntervalSince(lastOverspeedVoiceTime) >= 16.0 {
                lastOverspeedVoiceTime = now
                speakVietnamese("Quá tốc độ. Giới hạn \(limit) ki lô mét trên giờ")
            }
        }

        if snap.gpsDetail != lastDisplayedGpsDetail {
            lastDisplayedGpsDetail = snap.gpsDetail
            drawerGpsLabel.text = snap.gpsDetail
        }

        if drawerLiveSwitch.isOn != snap.liveActivityRunning {
            drawerLiveSwitch.isOn = snap.liveActivityRunning
        }
        if drawerAiSwitch.isOn != snap.aiCameraActive {
            drawerAiSwitch.isOn = snap.aiCameraActive
        }
        let vehSummary = VehicleProfileStore.shared.summaryTitle
        if vehSummary != lastDisplayedVehicleSummary {
            lastDisplayedVehicleSummary = vehSummary
            styleDrawerVehicleButton()
        }

        // Update Drawer Trip Telemetry Card at most once per second while drawer is visible
        if !drawerBackdrop.isHidden && Date().timeIntervalSince(lastTripRenderTime) >= 1.0 {
            updateTripSummaryLabels(from: snap)
        }

        if snap.aiCameraActive {
            aiCameraPip.update(with: snap)
        }

        if lastDisplayedAiActive != snap.aiCameraActive {
            lastDisplayedAiActive = snap.aiCameraActive
            aiCamBtn.backgroundColor = snap.aiCameraActive ? AppTheme.accentGreen : .clear
            aiCamBtn.tintColor = snap.aiCameraActive ? .white : AppTheme.iconPrimary
        }

        // Update GOFA Floating Road Name Pill
        let cleanRoad = snap.currentRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanRoad.isEmpty && !isAdasMode {
            if cleanRoad != lastDisplayedRoadName {
                lastDisplayedRoadName = cleanRoad
                roadNameLabel.text = cleanRoad
            }
            if roadNamePill.isHidden {
                roadNamePill.isHidden = false
                UIView.animate(withDuration: 0.22) {
                    self.roadNamePill.alpha = (self.sheetDetent == .expanded) ? 0 : 1
                }
            }
        } else if !roadNamePill.isHidden {
            UIView.animate(withDuration: 0.18, animations: {
                self.roadNamePill.alpha = 0
            }, completion: { _ in
                self.roadNamePill.isHidden = true
            })
        }

        // Update GOFA Camera Countdown Badge (show when OSM speed or red-light camera within 500m)
        let camThresholdM = AppTheme.cameraAlertMeters
        if let camDist = snap.nearbyCameraMeters, camDist <= camThresholdM, !isAdasMode {
            gofaCameraDistLabel.text = "\(camDist)m"
            if snap.nearbyCameraIsRedLight {
                gofaCameraSubLabel.text = camDist <= 150 ? "Đèn đỏ ngay trước!" : "Camera đèn đỏ"
                gofaCameraBadge.layer.borderColor = UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1).cgColor
            } else {
                gofaCameraSubLabel.text = camDist <= 150 ? "Camera ngay trước!" : "Camera tốc độ"
                gofaCameraBadge.layer.borderColor = AppTheme.accentRed.cgColor
            }
            if gofaCameraBadge.isHidden {
                gofaCameraBadge.isHidden = false
                updatePipPositionForGuidance(animated: true)
                UIView.animate(withDuration: 0.22) {
                    self.gofaCameraBadge.alpha = 1
                }
            }
        } else if !gofaCameraBadge.isHidden {
            gofaCameraBadge.isHidden = true
            gofaCameraBadge.alpha = 0
            updatePipPositionForGuidance(animated: true)
        }

        if snap.speedLimitFromSign, let st = snap.lastSignTime, st != lastAnnouncedSignTime {
            lastAnnouncedSignTime = st
            showToast("Đã đọc biển báo: \(snap.speedLimitKmh) km/h")
        }

        // Sync real OpenStreetMap speed cameras & traffic signals onto 3D map (only when changed)
        let currentIds = snap.osmNodes.map { $0.id }
        if currentIds != lastOsmNodeIds {
            lastOsmNodeIds = currentIds
            if !osmAnnotations.isEmpty {
                mapView.removeAnnotations(osmAnnotations)
                osmAnnotations.removeAll()
            }
            for node in snap.osmNodes {
                let kind: RoadAlertKind
                let sub: String
                if node.isRedLightCamera && !node.isSpeedCamera {
                    kind = .redLightCam
                    sub = "Camera phạt nguội đèn đỏ (OSM)"
                } else if node.isSpeedCamera {
                    kind = .speedCam
                    sub = node.maxspeed.map { "Giới hạn \($0) km/h (OSM)" } ?? "Camera phạt nguội tốc độ (OSM)"
                } else {
                    kind = .trafficLight
                    sub = "Đèn tín hiệu giao thông (OSM)"
                }
                let ann = RoadAlertAnnotation(
                    coordinate: CLLocationCoordinate2D(latitude: node.latitude, longitude: node.longitude),
                    kind: kind,
                    subtitle: sub
                )
                osmAnnotations.append(ann)
            }
            if !osmAnnotations.isEmpty {
                mapView.addAnnotations(osmAnnotations)
            }
        }

        // Sync OSM road lane markings (solid yellow centerlines + dashed white lane dividers + bridges/tunnels)
        syncLaneMarkingOverlays(from: snap.osmRoadGeometries, force: false)

        // Proximity voice + toast warning for real OSM speed / red-light camera within 300m (throttled every 25s)
        if let camDist = snap.nearbyCameraMeters, camDist <= camThresholdM {
            let now = Date()
            if now.timeIntervalSince(lastCameraAlertTime) >= 25.0 {
                lastCameraAlertTime = now
                if snap.nearbyCameraIsRedLight {
                    showToast("Camera phạt nguội đèn đỏ phía trước ~\(camDist)m")
                    if !isAudioMuted {
                        AudioServicesPlaySystemSound(1054)
                        speakVietnamese("Phía trước \(camDist) mét có camera phạt nguội đèn đỏ")
                    }
                } else {
                    showToast("Camera phạt nguội phía trước ~\(camDist)m")
                    if !isAudioMuted {
                        AudioServicesPlaySystemSound(1054)
                        speakVietnamese("Phía trước \(camDist) mét có camera tốc độ, tối đa \(limit) ki lô mét trên giờ")
                    }
                }
            }
        }

        // Driver Fatigue Continuous-Driving Monitor (runs even when ADAS camera is off)
        do {
            let nowFatigue = Date()
            let curSpd = snap.speedKmh ?? 0
            if let prevTick = lastDriveTickTime {
                let dtDrive = min(5.0, max(0.0, nowFatigue.timeIntervalSince(prevTick)))
                if curSpd >= 10 {
                    continuousDriveSeconds += dtDrive
                    stoppedRestSince = nil
                } else if curSpd <= 2 {
                    if stoppedRestSince == nil {
                        stoppedRestSince = nowFatigue
                    } else if nowFatigue.timeIntervalSince(stoppedRestSince!) >= 600.0 {
                        // Driver rested >= 10 minutes -> reset fatigue clock
                        continuousDriveSeconds = 0
                        stoppedRestSince = nil
                    }
                }
            }
            lastDriveTickTime = nowFatigue

            let hour = Calendar.current.component(.hour, from: nowFatigue)
            let isLateNight = (hour >= 22 || hour < 5)
            let fatigueLimitSec: TimeInterval = isLateNight ? 5400.0 : 7200.0 // 1h30 at night, 2h daytime
            if continuousDriveSeconds >= fatigueLimitSec && nowFatigue.timeIntervalSince(lastContinuousFatigueAlertAt) >= 1800.0 {
                lastContinuousFatigueAlertAt = nowFatigue
                continuousFatigueBannerUntil = nowFatigue.addingTimeInterval(10.0)
                let mins = Int(continuousDriveSeconds / 60.0)
                let labelStr = isLateNight ? "Đã lái đêm \(mins) phút • Nghỉ ngơi!" : "Đã lái liên tục 2 giờ • Nghỉ ngơi!"
                TelemetryStore.shared.update { s in
                    s.fatigueWarningText = labelStr
                    s.continuousDriveMinutes = mins
                }
                showToast(labelStr)
                if !isAudioMuted {
                    AudioServicesPlaySystemSound(1052)
                    let speechMsg = isLateNight
                        ? "Bạn đã lái xe ban đêm hơn 1 tiếng 30 phút, hãy tìm chỗ dừng nghỉ ngơi cho tỉnh táo"
                        : "Bạn đã lái xe liên tục 2 tiếng, hãy tìm chỗ dừng nghỉ ngơi cho an toàn"
                    speakVietnamese(speechMsg)
                }
            } else if continuousFatigueBannerUntil != .distantPast && nowFatigue > continuousFatigueBannerUntil {
                continuousFatigueBannerUntil = .distantPast
                TelemetryStore.shared.update { s in
                    if let curTxt = s.fatigueWarningText, curTxt.hasPrefix("Đã lái") {
                        s.fatigueWarningText = nil
                    }
                }
            }
        }

        // Smart Vietnamese ADAS Voice Coach (priority-queued, respects mute switch, never fights turn-by-turn)
        if snap.aiCameraActive, snap.aiVoiceCueId > lastSpokenAdasCueId, let cue = snap.aiVoiceCue {
            lastSpokenAdasCueId = snap.aiVoiceCueId
            if !isAudioMuted {
                let nowVoice = Date()
                if snap.aiVoicePriority >= 3 {
                    lastAdasSpeechTime = nowVoice
                    AudioServicesPlaySystemSound(1052)
                    speakVietnamese(cue)
                } else if snap.aiVoicePriority == 2 && nowVoice.timeIntervalSince(lastAdasSpeechTime) >= 2.2 {
                    lastAdasSpeechTime = nowVoice
                    AudioServicesPlaySystemSound(1054)
                    if !speechSynthesizer.isSpeaking {
                        speakVietnamese(cue)
                    }
                } else if snap.aiVoicePriority == 1 && !speechSynthesizer.isSpeaking && nowVoice.timeIntervalSince(lastAdasSpeechTime) >= 3.0 {
                    lastAdasSpeechTime = nowVoice
                    speakVietnamese(cue)
                }
            }
        }

        // Rotate Waze 3D Cyan Chevron Puck smoothly to match live vehicle heading
        if let puck = mapView.view(for: mapView.userLocation) as? WazeChevronPuckView {
            puck.updateHeading(courseDeg: snap.courseDeg, mapHeadingDeg: mapView.camera.heading)
        }

        // Live standalone turn-by-turn navigation tracking
        if isNavigating, let loc = snap.currentLocation, loc.horizontalAccuracy <= 45 {
            updateLiveNavigationProgress(location: loc)
        }

        // First accurate GPS lock — use native 120Hz Apple MapKit camera (zero gesture conflict!)
        if !hasCenteredOnRealGPS, let loc = snap.currentLocation, loc.horizontalAccuracy <= 40 {
            hasCenteredOnRealGPS = true
            let cam = MKMapCamera(
                lookingAtCenter: loc.coordinate,
                fromDistance: 420,
                pitch: is3DMode ? 60 : 0,
                heading: max(0, snap.courseDeg)
            )
            animateMapCamera(cam, duration: 0.65)
            mapView.setUserTrackingMode(is3DMode ? .followWithHeading : .follow, animated: true)
        }
    }

    // MARK: - Actions
    private func updateTripSummaryLabels(from snap: TelemetrySnapshot) {
        lastTripRenderTime = Date()
        let km = snap.tripDistanceMeters / 1000.0
        tripDistValueLabel.text = km < 10.0 ? String(format: "%.2f km", km) : String(format: "%.1f km", km)
        tripMaxSpeedValueLabel.text = "\(snap.tripMaxSpeedKmh) km/h"

        let totalMins = Int((snap.tripMovingSeconds / 60.0).rounded())
        if totalMins >= 60 {
            tripDurationValueLabel.text = "\(totalMins / 60)g \(totalMins % 60)p"
        } else {
            tripDurationValueLabel.text = "\(totalMins) phút"
        }

        let avgKmh: Int
        if snap.tripMovingSeconds >= 5.0 {
            avgKmh = Int(((snap.tripDistanceMeters / snap.tripMovingSeconds) * 3.6).rounded())
        } else {
            avgKmh = 0
        }
        tripAvgSpeedValueLabel.text = "\(avgKmh) km/h"
    }

    @objc private func resetTripStatsTapped() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        TelemetryStore.shared.resetTripStats()
        updateTripSummaryLabels(from: TelemetryStore.shared.snapshot)
        showToast("Đã đặt lại thống kê hành trình")
    }

    @objc private func toggleHudMirrorMode() {
        guard isAdasMode else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        setHudMirrorMode(!isHudMirrorMode)
    }

    private func setHudMirrorMode(_ enabled: Bool) {
        isHudMirrorMode = enabled
        adasRoadView.isHudMirrorMode = enabled
        hudMirrorBtn.backgroundColor = enabled ? AppTheme.accentCyan : .clear
        hudMirrorBtn.tintColor = enabled ? .white : AppTheme.iconPrimary

        let transform = enabled ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        UIView.animate(withDuration: 0.30, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            self.adasRoadView.layer.transform = transform
            self.speedCircle.layer.transform = transform
            self.limitCircle.layer.transform = transform
            self.laneGuidanceCard.layer.transform = transform
            self.bottomSheet.alpha = enabled ? 0 : 1
            self.alertBtn.alpha = enabled ? 0 : 1
            self.aiCameraPip.alpha = enabled ? 0 : (TelemetryStore.shared.snapshot.aiCameraActive ? 1 : 0)
        }
        bottomSheet.isUserInteractionEnabled = !enabled
        alertBtn.isUserInteractionEnabled = !enabled
        if enabled {
            adasRoadView.viewportInsets = UIEdgeInsets(top: view.safeAreaInsets.top + 48, left: 0, bottom: view.safeAreaInsets.bottom + 12, right: 0)
            showToast("Chế độ Chiếu Kính Lái (HUD Mirror) • Đặt ngang taplo")
        } else {
            syncAdasViewportInsets()
        }
    }

    @objc private func toggleAdasMode() {
        isAdasMode.toggle()
        styleAdasToggleButton()

        if !isAdasMode && isHudMirrorMode {
            setHudMirrorMode(false)
        }

        let showingGuidance = !laneGuidanceCard.isHidden
        menuBtn.isHidden = isAdasMode || showingGuidance
        adasBackBtn.isHidden = !isAdasMode
        adasToggleBtn.isHidden = true
        toggle3DBtn.isHidden = isAdasMode
        gofa3DDivider?.isHidden = isAdasMode
        hudMirrorBtn.isHidden = !isAdasMode
        gofaHudMirrorDivider?.isHidden = !isAdasMode
        syncCompactOrientationControls()
        zoomInBtn.isHidden = isAdasMode
        zoomOutBtn.isHidden = isAdasMode
        recenterBtn.isHidden = isAdasMode
        if isAdasMode {
            roadNamePill.isHidden = true
            roadNamePill.alpha = 0
            gofaCameraBadge.isHidden = true
            gofaCameraBadge.alpha = 0
            // Auto-collapse bottom sheet when entering ADAS 3D so Ego Car & highway get maximum viewport
            if sheetDetent != .collapsed {
                applySheetDetent(.collapsed, animated: true)
            }
        }
        updatePipPositionForGuidance(animated: false)

        updateIdleTimerState()
        if isAdasMode {
            syncAdasViewportInsets()
            adasRoadView.isHidden = false
            adasRoadView.startAnimation()
            UIView.animate(withDuration: 0.25) {
                self.adasRoadView.alpha = 1
            }
        } else {
            adasRoadView.stopAnimation()
            UIView.animate(withDuration: 0.22, animations: {
                self.adasRoadView.alpha = 0
            }, completion: { _ in
                self.adasRoadView.isHidden = true
            })
            refreshTelemetryUI()
        }
    }

    @objc private func openAdasFromMenu() {
        closeDrawer()
        if !isAdasMode {
            toggleAdasMode()
        }
    }

    @objc private func toggleAiCamera() {
        let currentlyActive = TelemetryStore.shared.snapshot.aiCameraActive
        if currentlyActive {
            AdasVisionEngine.shared.stop()
            updateIdleTimerState()
            UIView.animate(withDuration: 0.2, animations: {
                self.aiCameraPip.alpha = 0
            }, completion: { _ in
                self.aiCameraPip.isHidden = true
            })
        } else {
            AdasVisionEngine.shared.start { [weak self] ok in
                guard let self = self else { return }
                if ok {
                    self.updateIdleTimerState()
                    self.updatePipPositionForGuidance(animated: false)
                    self.aiCameraPip.isHidden = false
                    UIView.animate(withDuration: 0.25) {
                        self.aiCameraPip.alpha = 1
                    }
                    self.showToast("AI Vision: Đang quét xe & biển báo")
                } else {
                    self.showToast("Vui lòng cấp quyền Camera")
                }
            }
        }
    }

    @objc private func toggleAudio() {
        isAudioMuted.toggle()
        let sym = isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        audioBtn.setImage(UIImage(systemName: sym, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate), for: .normal)
        audioBtn.tintColor = isAudioMuted ? AppTheme.accentRed : AppTheme.iconPrimary
    }

    private func animateMapCamera(_ cam: MKMapCamera, duration: TimeInterval = 0.52) {
        MKMapView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
            animations: {
                self.mapView.camera = cam
            },
            completion: nil
        )
    }

    private func scheduleNavigationAutoRecenter() {
        mapAutoRecenterTimer?.invalidate()
        guard isNavigating else { return }
        mapAutoRecenterTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
            guard let self = self, self.isNavigating else { return }
            self.recenterOnGPS()
        }
    }

    @objc private func toggle3DMode() {
        is3DMode.toggle()
        toggle3DBtn.setTitle(is3DMode ? "3D" : "2D", for: .normal)
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.pitch = is3DMode ? 58 : 0
        animateMapCamera(cam, duration: 0.48)
    }

    @objc private func zoomIn() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = max(140, cam.centerCoordinateDistance * 0.58)
        animateMapCamera(cam, duration: 0.42)
    }

    @objc private func zoomOut() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(50000, cam.centerCoordinateDistance * 1.65)
        animateMapCamera(cam, duration: 0.42)
    }

    @objc private func recenterOnGPS() {
        mapAutoRecenterTimer?.invalidate()
        UrbanGpsEngine.shared.requestFreshLocation()
        guard let coord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.location?.coordinate else {
            showToast("Đang chờ tín hiệu GPS…")
            return
        }
        let cam = MKMapCamera(
            lookingAtCenter: coord,
            fromDistance: isNavigating ? 260 : 420,
            pitch: is3DMode ? 58 : 0,
            heading: is3DMode ? max(0, TelemetryStore.shared.snapshot.courseDeg) : 0
        )
        animateMapCamera(cam, duration: 0.55)
        mapView.setUserTrackingMode(is3DMode ? .followWithHeading : .follow, animated: true)
    }

    @objc private func reportAlertTapped() {
        let sheet = UIAlertController(title: "Báo cảnh báo tại vị trí hiện tại", message: "Ghim lên bản đồ tại vị trí GPS của bạn", preferredStyle: .actionSheet)
        let kinds: [RoadAlertKind] = [.speedCam, .redLightCam, .trafficLight, .roadwork, .congestion]
        for kind in kinds {
            sheet.addAction(UIAlertAction(title: kind.rawValue, style: .default) { [weak self] _ in
                self?.dropUserAlert(kind: kind)
            })
        }
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        present(sheet, animated: true)
    }

    private func dropUserAlert(kind: RoadAlertKind) {
        let coord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.centerCoordinate
        let ann = RoadAlertAnnotation(coordinate: coord, kind: kind, subtitle: "Vừa báo cáo")
        mapView.addAnnotation(ann)
        showToast("Đã ghim: \(kind.rawValue)")
    }

    @objc private func openSearch() {
        applySheetDetent(.medium, animated: true)
        presentSearch(assignMode: nil)
    }

    @objc private func dismissExpandedSheet() {
        applySheetDetent(.medium, animated: true)
    }

    @objc private func toggleBottomSheetDetent() {
        switch sheetDetent {
        case .collapsed:
            applySheetDetent(.medium, animated: true)
        case .medium:
            applySheetDetent(.expanded, animated: true)
        case .expanded:
            applySheetDetent(.medium, animated: true)
        }
    }

    private func sheetDetentHeight(for detent: SheetDetent) -> CGFloat {
        let safeBottom = view.safeAreaInsets.bottom
        let safeTop = view.safeAreaInsets.top
        let totalH = max(view.bounds.height, 360)
        let isLandscape = view.bounds.width > view.bounds.height

        // Compact Navigation Footer: when actively navigating, searchBar & chipRow are hidden so routeBanner sits sleekly at bottom
        if isNavigating && !routeBanner.isHidden {
            let navCompactH = 22 + 2 + (routeBannerHeightConstraint?.constant ?? 104) + max(14, safeBottom + 4)
            let navExpandedH = min(totalH - safeTop - 16, max(navCompactH + 100, totalH * 0.65))
            switch detent {
            case .collapsed, .medium:
                return min(navCompactH, isLandscape ? totalH * 0.44 : navCompactH)
            case .expanded:
                return navExpandedH
            }
        }

        // Mức 1 (Collapsed): Grabber (22) + gap (2) + Search Bar (46) + balanced bottom bezel fit
        let bottomFit = max(14, safeBottom - 6)
        let collapsedH = 22 + 2 + 46 + bottomFit

        // Mức 2 (Medium): Search + (RouteBanner if visible) + Shortcuts + peek of "Gần đây" like Waze
        let rawMediumH: CGFloat
        if !routeBanner.isHidden {
            let rbH = routeBannerHeightConstraint?.constant ?? 104
            rawMediumH = 22 + 2 + 46 + 12 + rbH + 12 + 44 + max(20, safeBottom + 4)
        } else if !recentPlaces.isEmpty {
            rawMediumH = min(max(296, totalH * 0.41), 356)
        } else {
            rawMediumH = 22 + 2 + 46 + 12 + 44 + 78 + max(14, safeBottom)
        }
        // In Landscape, cap medium height so speedCircle, recenterBtn & alertBtn ALWAYS stay safely onscreen!
        let mediumH = isLandscape ? min(rawMediumH, max(collapsedH + 34, totalH * 0.42)) : rawMediumH

        // Mức 3 (Expanded): Full Waze recent-places drawer up near top safe area
        let expandedH = max(mediumH + 80, totalH - safeTop - 10)

        switch detent {
        case .collapsed: return collapsedH
        case .medium: return mediumH
        case .expanded: return expandedH
        }
    }

    private func syncSheetDependentUI(height: CGFloat) {
        let collapsedH = sheetDetentHeight(for: .collapsed)
        let mediumH = sheetDetentHeight(for: .medium)
        let expandedH = sheetDetentHeight(for: .expanded)

        // Keep speedCircle & alertBtn riding smoothly above the sheet between collapsed & medium,
        // then stay put and fade out smoothly as sheet expands over them (just like Waze).
        let clampedHudH = min(height, mediumH)
        speedCircleBottomConstraint?.constant = -(clampedHudH + 14)
        alertBtnBottomConstraint?.constant = -(clampedHudH + 16)
        roadNamePillBottomConstraint?.constant = -(clampedHudH + 18)

        let expandProgress = max(0, min(1, (height - mediumH) / max(1, expandedH - mediumH)))
        let hudAlpha = isHudMirrorMode ? 1 : max(0, 1 - expandProgress * 2.2)
        speedCircle.alpha = hudAlpha
        limitCircle.alpha = hudAlpha
        recenterBtn.alpha = hudAlpha
        alertBtn.alpha = isHudMirrorMode ? 0 : hudAlpha
        roadNamePill.alpha = roadNamePill.isHidden ? 0 : hudAlpha

        sheetBackdropView.alpha = expandProgress
        sheetBackdropView.isUserInteractionEnabled = expandProgress > 0.15

        // Fade routeBanner, chipRow & recents cleanly when tucking down to search-bar-only collapsed state
        let revealProgress = isNavigating ? 1.0 : max(0, min(1, (height - collapsedH) / max(1, mediumH - collapsedH)))
        recentSectionContainer.alpha = isNavigating ? expandProgress : revealProgress
        chipRow.alpha = isNavigating ? 0 : revealProgress
        routeBanner.alpha = routeBanner.isHidden ? 0 : (isNavigating ? 1.0 : revealProgress)

        // Keep map center balanced above the sheet & keep ADAS 3D viewport framed cleanly
        mapView.layoutMargins = UIEdgeInsets(top: 12, left: 0, bottom: clampedHudH, right: 0)
        recentTableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: max(20, view.safeAreaInsets.bottom + 14), right: 0)
        if !isHudMirrorMode {
            let topBarMaxY = !laneGuidanceCard.isHidden ? max(view.safeAreaInsets.top + 88, laneGuidanceCard.frame.maxY + 8) : (view.safeAreaInsets.top + 56)
            adasRoadView.viewportInsets = UIEdgeInsets(top: topBarMaxY, left: 0, bottom: clampedHudH + 10, right: 0)
        }
    }

    private func applySheetDetent(_ detent: SheetDetent, animated: Bool) {
        let changed = (sheetDetent != detent)
        sheetDetent = detent
        let targetH = sheetDetentHeight(for: detent)
        bottomSheetHeightConstraint?.constant = targetH
        recentTableView.isScrollEnabled = (detent == .expanded)
        chipRow.isUserInteractionEnabled = (detent != .collapsed) && !isNavigating
        routeBanner.isUserInteractionEnabled = (detent != .collapsed) || isNavigating
        if detent != .expanded && recentTableView.contentOffset.y > 0 {
            recentTableView.setContentOffset(.zero, animated: animated)
        }
        if changed && animated {
            sheetHaptic.selectionChanged()
        }
        if animated {
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    self.syncSheetDependentUI(height: targetH)
                    self.view.layoutIfNeeded()
                },
                completion: nil
            )
        } else {
            syncSheetDependentUI(height: targetH)
            view.layoutIfNeeded()
        }
    }

    @objc private func handleBottomSheetPan(_ gesture: UIPanGestureRecognizer) {
        let collapsedH = sheetDetentHeight(for: .collapsed)
        let mediumH = sheetDetentHeight(for: .medium)
        let expandedH = sheetDetentHeight(for: .expanded)

        switch gesture.state {
        case .began:
            sheetPanStartHeight = bottomSheetHeightConstraint?.constant ?? mediumH
            sheetHaptic.prepare()
        case .changed:
            let dy = gesture.translation(in: view).y
            let raw = sheetPanStartHeight - dy
            let clamped: CGFloat
            if raw < collapsedH {
                clamped = collapsedH - (collapsedH - raw) * 0.16
            } else if raw > expandedH {
                clamped = expandedH + (raw - expandedH) * 0.16
            } else {
                clamped = raw
            }
            bottomSheetHeightConstraint?.constant = clamped
            syncSheetDependentUI(height: clamped)
            view.layoutIfNeeded()
        case .ended, .cancelled:
            let velocityY = gesture.velocity(in: view).y
            let cur = bottomSheetHeightConstraint?.constant ?? mediumH
            let target: SheetDetent
            if velocityY < -1400 {
                target = .expanded
            } else if velocityY > 1400 {
                target = .collapsed
            } else if velocityY < -360 {
                // Swipe up one level
                target = (cur < mediumH - 12) ? .medium : .expanded
            } else if velocityY > 360 {
                // Swipe down one level
                target = (cur > mediumH + 12) ? .medium : .collapsed
            } else {
                // Snap to nearest of the 3 detents
                let dCol = abs(cur - collapsedH)
                let dMed = abs(cur - mediumH)
                let dExp = abs(cur - expandedH)
                if dCol <= dMed && dCol <= dExp {
                    target = .collapsed
                } else if dMed <= dExp {
                    target = .medium
                } else {
                    target = .expanded
                }
            }
            applySheetDetent(target, animated: true)
        default:
            break
        }
    }

    private func reloadRecentPlaces() {
        recentPlaces = PlacesStore.shared.recent
        if recentPlaces.isEmpty {
            let emptyLabel = UILabel()
            emptyLabel.text = "Chưa có địa điểm tìm kiếm gần đây\nChạm \"Bạn muốn đi đâu?\" để bắt đầu"
            emptyLabel.font = AppleFont.sf(14, weight: .medium)
            emptyLabel.textColor = AppTheme.textSecondary
            emptyLabel.textAlignment = .center
            emptyLabel.numberOfLines = 0
            recentTableView.backgroundView = emptyLabel
        } else {
            recentTableView.backgroundView = nil
        }
        recentTableView.reloadData()
    }

    // MARK: - UIGestureRecognizerDelegate
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === mapTapGesture {
            return true
        }
        return false
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === sheetPanGesture, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let loc = pan.location(in: recentTableView)
        if sheetDetent == .expanded && recentTableView.bounds.contains(loc) {
            let vel = pan.velocity(in: view)
            // Let table scroll naturally when dragging up, or dragging down while scrolled past top
            if vel.y < 0 || recentTableView.contentOffset.y > 2 {
                return false
            }
        }
        return true
    }

    // MARK: - UITableViewDataSource & UITableViewDelegate (Waze "Gần đây" in Bottom Sheet)
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return recentPlaces.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: WazeRecentPlaceCell.reuseId, for: indexPath) as? WazeRecentPlaceCell else {
            return UITableViewCell()
        }
        cell.configure(with: recentPlaces[indexPath.row])
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < recentPlaces.count else { return }
        let item = recentPlaces[indexPath.row]
        PlacesStore.shared.addRecent(item)
        reloadRecentPlaces()
        routeTo(item: item)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let deleteAction = UIContextualAction(style: .destructive, title: "Xóa") { [weak self] _, _, done in
            guard let self = self, indexPath.row < self.recentPlaces.count else {
                done(false)
                return
            }
            let target = self.recentPlaces[indexPath.row]
            PlacesStore.shared.recent = PlacesStore.shared.recent.filter { $0.id != target.id && $0.name != target.name }
            self.reloadRecentPlaces()
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [deleteAction])
    }

    @objc private func goHomeTapped() {
        if let home = PlacesStore.shared.home {
            routeTo(item: home)
        } else {
            presentSearch(assignMode: .home)
        }
    }

    @objc private func goWorkTapped() {
        if let work = PlacesStore.shared.work {
            routeTo(item: work)
        } else {
            presentSearch(assignMode: .work)
        }
    }

    @objc private func editHomeLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        openSavedPlacesSheet()
    }

    @objc private func editWorkLongPress(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        openSavedPlacesSheet()
    }

    @objc private func openSavedPlacesFromMenu() {
        closeDrawer()
        openSavedPlacesSheet()
    }

    @objc private func cycleSpeedLimitTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        TelemetryStore.shared.cycleSpeedLimit()
        let lim = TelemetryStore.shared.snapshot.speedLimitKmh
        showToast("Giới hạn tốc độ: \(lim) km/h (Thủ công)")
    }

    @objc private func cameraAlertDistanceChanged() {
        let presets = [300, 500, 800]
        let idx = max(0, min(presets.count - 1, drawerCamDistControl.selectedSegmentIndex))
        AppTheme.cameraAlertMeters = presets[idx]
        showToast("Báo camera phạt nguội trước \(presets[idx])m")
    }

    @objc private func toggleAvoidTolls() {
        AppTheme.avoidTolls = drawerAvoidTollsSwitch.isOn
        styleAvoidRouteButton()
        if let dest = activeDestination { routeTo(item: dest) }
    }

    @objc private func toggleAvoidHighways() {
        AppTheme.avoidHighways = drawerAvoidHighwaysSwitch.isOn
        styleAvoidRouteButton()
        if let dest = activeDestination { routeTo(item: dest) }
    }

    private func styleAvoidRouteButton() {
        let activeCount = (AppTheme.avoidTolls ? 1 : 0) + (AppTheme.avoidHighways ? 1 : 0)
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.title = activeCount > 0 ? "Tránh (\(activeCount))" : "Tránh"
        cfg.image = UIImage(systemName: "slider.horizontal.3", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        cfg.imagePadding = 4
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 12, weight: .semibold, rounded: true)
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        if activeCount > 0 {
            cfg.baseBackgroundColor = UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 1.0)
            cfg.baseForegroundColor = .white
        } else {
            cfg.baseBackgroundColor = AppTheme.subtleBg
            cfg.baseForegroundColor = AppTheme.textPrimary
        }
        avoidRouteBtn.configuration = cfg
    }

    @objc private func openAvoidOptionsSheet() {
        let sheet = UIAlertController(title: "Tùy chọn tránh đường", message: "Áp dụng cho chế độ dẫn đường Ô tô", preferredStyle: .actionSheet)
        let tollMark = AppTheme.avoidTolls ? "✓ " : ""
        let hwyMark = AppTheme.avoidHighways ? "✓ " : ""
        sheet.addAction(UIAlertAction(title: "\(tollMark)Tránh trạm thu phí", style: .default) { [weak self] _ in
            AppTheme.avoidTolls.toggle()
            self?.drawerAvoidTollsSwitch.isOn = AppTheme.avoidTolls
            self?.styleAvoidRouteButton()
            if let dest = self?.activeDestination { self?.routeTo(item: dest) }
        })
        sheet.addAction(UIAlertAction(title: "\(hwyMark)Tránh đường cao tốc", style: .default) { [weak self] _ in
            AppTheme.avoidHighways.toggle()
            self?.drawerAvoidHighwaysSwitch.isOn = AppTheme.avoidHighways
            self?.styleAvoidRouteButton()
            if let dest = self?.activeDestination { self?.routeTo(item: dest) }
        })
        sheet.addAction(UIAlertAction(title: "Đóng", style: .cancel))
        present(sheet, animated: true)
    }

    @objc private func voiceSearchTapped() {
        if isListeningVoice {
            stopVoiceListening(commitResult: true)
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] authStatus in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard authStatus == .authorized else {
                    self.showToast("Cần cấp quyền Nhận diện giọng nói trong Cài đặt")
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        if granted {
                            self.startVoiceListening()
                        } else {
                            self.showToast("Cần cấp quyền Micro để tìm bằng giọng nói")
                        }
                    }
                }
            }
        }
    }

    private func startVoiceListening() {
        stopVoiceListening(commitResult: false)
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            showToast("Nhận diện giọng nói tiếng Việt tạm không khả dụng")
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            showToast("Không thể mở Micro")
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        voiceRecognitionReq = req
        lastRecognizedVoiceText = ""
        isListeningVoice = true
        voiceSearchBtn.tintColor = AppTheme.accentRed
        searchPlaceholderLabel.text = "Đang nghe… (nói địa điểm hoặc 'Về nhà')"

        let inputNode = voiceAudioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            stopVoiceListening(commitResult: false)
            showToast("Micro tạm thời chưa sẵn sàng")
            return
        }
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.voiceRecognitionReq?.append(buffer)
        }

        voiceAudioEngine.prepare()
        do {
            try voiceAudioEngine.start()
        } catch {
            stopVoiceListening(commitResult: false)
            showToast("Lỗi khởi động Micro")
            return
        }

        voiceSilenceTimer = Timer.scheduledTimer(withTimeInterval: 5.5, repeats: false) { [weak self] _ in
            self?.stopVoiceListening(commitResult: true)
        }

        voiceRecognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            if let res = result {
                let text = res.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    self.lastRecognizedVoiceText = text
                    DispatchQueue.main.async {
                        self.searchPlaceholderLabel.text = text
                        self.voiceSilenceTimer?.invalidate()
                        self.voiceSilenceTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                            self?.stopVoiceListening(commitResult: true)
                        }
                    }
                }
                if res.isFinal {
                    DispatchQueue.main.async {
                        self.stopVoiceListening(commitResult: true)
                    }
                }
            } else if error != nil {
                DispatchQueue.main.async {
                    self.stopVoiceListening(commitResult: !self.lastRecognizedVoiceText.isEmpty)
                }
            }
        }
    }

    private func stopVoiceListening(commitResult: Bool) {
        voiceSilenceTimer?.invalidate()
        voiceSilenceTimer = nil
        if voiceAudioEngine.isRunning {
            voiceAudioEngine.stop()
            voiceAudioEngine.inputNode.removeTap(onBus: 0)
        }
        voiceRecognitionReq?.endAudio()
        voiceRecognitionReq = nil
        voiceRecognitionTask?.cancel()
        voiceRecognitionTask = nil

        let wasListening = isListeningVoice
        isListeningVoice = false
        voiceSearchBtn.tintColor = AppTheme.textSecondary
        searchPlaceholderLabel.text = "Bạn muốn đi đâu?"

        // Restore playback ducking session for TTS voice guidance
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])

        guard wasListening && commitResult else { return }
        let spoken = lastRecognizedVoiceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        let lower = spoken.lowercased()
        if lower.contains("về nhà") || lower == "nhà" {
            goHomeTapped()
        } else if lower.contains("cơ quan") || lower.contains("công ty") {
            goWorkTapped()
        } else {
            presentSearch(assignMode: nil, initialQuery: spoken)
        }
    }

    @objc private func openSavedPlacesSheet() {
        let userCoord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.location?.coordinate
        let curRoad = TelemetryStore.shared.snapshot.currentRoadName
        let vc = SavedPlacesViewController(userCoord: userCoord, currentRoadName: curRoad)
        vc.onSelectNavigate = { [weak self] item in
            guard let self = self else { return }
            PlacesStore.shared.addRecent(item)
            self.reloadRecentPlaces()
            self.routeTo(item: item)
        }
        let nav = UINavigationController(rootViewController: vc)
        nav.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large(), .medium()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentSearch(assignMode: SearchAssignMode?, initialQuery: String? = nil) {
        let vc = WazeSearchViewController(assignMode: assignMode, userCoord: TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.coordinate, initialQuery: initialQuery)
        vc.modalPresentationStyle = .fullScreen
        vc.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        vc.onSelectPlace = { [weak self] item in
            guard let self = self else { return }
            if let mode = assignMode {
                if mode == .home { PlacesStore.shared.home = item }
                if mode == .work { PlacesStore.shared.work = item }
            }
            PlacesStore.shared.addRecent(item)
            self.reloadRecentPlaces()
            self.routeTo(item: item)
        }
        present(vc, animated: true)
    }

    // MARK: - Routing + Destination Pin + Intersection Lane Guidance
    private func routeTo(item: SavedPlaceItem) {
        if isAdasMode { toggleAdasMode() }
        activeDestination = item

        let destCoord = CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude)

        if let old = currentDestAnnotation {
            mapView.removeAnnotation(old)
        }
        let destPin = DestinationAnnotation(coordinate: destCoord, title: item.name, subtitle: item.address)
        currentDestAnnotation = destPin
        mapView.addAnnotation(destPin)

        let originCoord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.location?.coordinate
        candidateRoutes = []
        selectedRouteIndex = 0
        clearAllRouteOverlays()
        rebuildAlternateRoutePills()

        routeBanner.isHidden = false
        applySheetDetent(.medium, animated: true)
        routeTitleLabel.text = item.name
        routeSubLabel.text = "Đang tính lộ trình…"

        guard let origin = originCoord else {
            routeSubLabel.text = item.address
            let cam = MKMapCamera(lookingAtCenter: destCoord, fromDistance: 900, pitch: is3DMode ? 45 : 0, heading: 0)
            mapView.setCamera(cam, animated: true)
            return
        }

        styleVehicleModeButtons()
        let selectedMode = currentNavMode
        routeSubLabel.text = (selectedMode == .motorbike) ? "Đang tìm tuyến xe máy (tránh cao tốc)…" : "Đang tính lộ trình ô tô…"

        clearAllRouteOverlays()
        MotorbikeRoutingEngine.shared.calculateRoutes(from: origin, to: destCoord, mode: selectedMode, avoidTolls: AppTheme.avoidTolls, avoidHighways: AppTheme.avoidHighways) { [weak self] routes in
            guard let self = self else { return }
            if !routes.isEmpty {
                self.candidateRoutes = routes
                self.selectedRouteIndex = 0
                self.applySelectedRoute(index: 0, fitCamera: true)
            } else {
                self.candidateRoutes = []
                self.rebuildAlternateRoutePills()
                self.routeSubLabel.text = item.address
                let cam = MKMapCamera(lookingAtCenter: destCoord, fromDistance: 900, pitch: self.is3DMode ? 45 : 0, heading: 0)
                self.mapView.setCamera(cam, animated: true)
            }
        }
    }

    @objc private func selectCarMode() {
        switchNavigationMode(to: .car)
    }

    @objc private func selectMotorbikeMode() {
        switchNavigationMode(to: .motorbike)
    }

    private func switchNavigationMode(to mode: NavigationVehicleMode) {
        guard currentNavMode != mode else { return }
        currentNavMode = mode
        styleVehicleModeButtons()
        TelemetryStore.shared.update { snap in
            snap.navVehicleMode = mode
            if mode == .motorbike && snap.speedLimitKmh > 60 && !snap.speedLimitFromSign {
                snap.speedLimitKmh = 60
                snap.speedLimitSource = "OSM (Xe máy)"
            }
        }
        if let dest = activeDestination {
            routeTo(item: dest)
        }
        showToast(mode == .motorbike ? "Chế độ Xe máy • Tránh cao tốc & đường cấm" : "Chế độ Ô tô • Dẫn đúng làn ô tô")
    }

    private func styleVehicleModeButtons() {
        let isCar = (currentNavMode == .car)
        func applyStyle(_ btn: UIButton, title: String, symbol: String, selected: Bool, activeColor: UIColor) {
            var cfg = UIButton.Configuration.filled()
            cfg.title = title
            cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13, weight: .bold, rounded: true)
            cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            cfg.imagePadding = 6
            cfg.cornerStyle = .capsule
            cfg.baseBackgroundColor = selected ? activeColor : AppTheme.subtleBg
            cfg.baseForegroundColor = selected ? .white : AppTheme.textSecondary
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
            btn.configuration = cfg
            btn.layer.borderWidth = selected ? 0 : 1
            btn.layer.borderColor = AppTheme.border.withAlphaComponent(0.6).cgColor
            btn.layer.cornerRadius = 17
        }
        applyStyle(carModeBtn, title: "Ô tô", symbol: "car.fill", selected: isCar, activeColor: AppTheme.accentCyan)
        applyStyle(motorbikeModeBtn, title: "Xe máy", symbol: "scooter", selected: !isCar, activeColor: AppTheme.accentGreen)
    }

    @objc private func clearActiveRoute() {
        stopInAppNavigation(announce: false)
        activeDestination = nil
        activeRoute = nil
        candidateRoutes = []
        selectedRouteIndex = 0
        laneGuidanceCard.isHidden = true
        nextTurnStrip.isHidden = true
        updatePipPositionForGuidance()
        clearAllRouteOverlays()
        if let pin = currentDestAnnotation {
            mapView.removeAnnotation(pin)
            currentDestAnnotation = nil
        }
        rebuildAlternateRoutePills()
        routeBanner.isHidden = true
        applySheetDetent(.medium, animated: true)
    }

    @objc private func toggleInAppNavigation() {
        if isNavigating {
            stopInAppNavigation(announce: false)
        } else {
            startInAppNavigation()
        }
    }

    private func startInAppNavigation() {
        guard let route = activeRoute else { return }
        isNavigating = true
        activeStepIndex = 0
        lastSpokenStepKey = ""
        updateNavButtonStyle()
        updateIdleTimerState()
        // Hide alternate routes once driving starts so map stays crystal clear
        if let current = activeRoute {
            candidateRoutes = [current]
            selectedRouteIndex = 0
            renderCandidateRouteOverlays()
            rebuildAlternateRoutePills()
        }

        if let loc = TelemetryStore.shared.snapshot.currentLocation {
            let cam = MKMapCamera(
                lookingAtCenter: loc.coordinate,
                fromDistance: 240,
                pitch: is3DMode ? 62 : 0,
                heading: max(0, TelemetryStore.shared.snapshot.courseDeg)
            )
            animateMapCamera(cam, duration: 0.55)
            mapView.setUserTrackingMode(.followWithHeading, animated: true)
            updateLiveNavigationProgress(location: loc)
        } else {
            mapView.setUserTrackingMode(.followWithHeading, animated: true)
        }

        let firstInstr = route.steps.first(where: { !$0.instructions.isEmpty && $0.distanceM > 15 })?.instructions ?? "Bắt đầu dẫn đường"
        showToast("Đang dẫn đường trực tiếp trong LaneView")
        speakVietnamese("Bắt đầu dẫn đường. \(firstInstr)")
    }

    private func stopInAppNavigation(announce: Bool) {
        if !isNavigating { return }
        isNavigating = false
        speechSynthesizer.stopSpeaking(at: .immediate)
        laneGuidanceCard.isHidden = true
        nextTurnStrip.isHidden = true
        updatePipPositionForGuidance(animated: true)
        updateNavButtonStyle()
        updateIdleTimerState()
        if announce {
            showToast("Đã đến đích!")
            speakVietnamese("Bạn đã đến nơi")
        }
    }

    private func updateNavButtonStyle() {
        var cfg = routeWazeBtn.configuration ?? UIButton.Configuration.filled()
        cfg.title = isNavigating ? "Dừng" : "Đi ngay"
        cfg.baseBackgroundColor = isNavigating ? AppTheme.accentRed : UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1.0)
        routeWazeBtn.configuration = cfg
        routeModeRow.isHidden = isNavigating
        navActionsRow.isHidden = !isNavigating
        searchBarContainer.isHidden = isNavigating
        chipRow.isHidden = isNavigating
        rebuildAlternateRoutePills()
        applySheetDetent(isAdasMode ? .collapsed : .medium, animated: true)
    }

    private func updateLiveNavigationProgress(location: CLLocation) {
        guard let route = activeRoute, let dest = activeDestination else { return }
        let destLoc = CLLocation(latitude: dest.latitude, longitude: dest.longitude)
        let distToDest = location.distance(from: destLoc)

        // Arrival check (<= 30m)
        if distToDest <= 30.0 {
            stopInAppNavigation(announce: true)
            return
        }

        // Advance active step based on proximity to maneuver points
        let validSteps = route.steps.filter { !$0.instructions.isEmpty }
        if !validSteps.isEmpty {
            let safeIdx = min(activeStepIndex, validSteps.count - 1)
            let curStep = validSteps[safeIdx]
            let stepEndCoord = curStep.maneuverCoordinate
            let distToManeuver = location.distance(from: CLLocation(latitude: stepEndCoord.latitude, longitude: stepEndCoord.longitude))

            if distToManeuver < 24.0 && safeIdx + 1 < validSteps.count {
                activeStepIndex = safeIdx + 1
            }

            let step = validSteps[min(activeStepIndex, validSteps.count - 1)]
            let targetCoord = step.maneuverCoordinate
            let liveDistM = Int(location.distance(from: CLLocation(latitude: targetCoord.latitude, longitude: targetCoord.longitude)).rounded())

            // Update Waze Full-Width Turn + "Sau đó" Next Turn card live
            let nextStepInstr = (activeStepIndex + 1 < validSteps.count) ? validSteps[activeStepIndex + 1].instructions : nil
            updateTurnCard(instructions: step.instructions, distM: max(10, liveDistM), nextInstructions: nextStepInstr)

            // Update live Waze-style ETA strip: "3 phút • 10:48 • 1.1 km"
            let speedMps = max(8.0, Double(TelemetryStore.shared.snapshot.speedKmh ?? 30) / 3.6)
            let remSec = distToDest / speedMps
            liveRemainingSec = remSec
            liveRemainingDistM = distToDest
            let etaMins = max(1, Int((remSec / 60.0).rounded()))
            let etaDate = Date().addingTimeInterval(remSec)
            let etaClock = Self.etaClockFormatter.string(from: etaDate)
            routeSubLabel.text = String(format: "%d phút • %@ • %.1f km", etaMins, etaClock, distToDest / 1000.0)

            // Voice guidance at 300m and 80m thresholds
            if liveDistM <= 310 && liveDistM >= 220 {
                let key = "\(activeStepIndex)_300"
                if lastSpokenStepKey != key {
                    lastSpokenStepKey = key
                    speakVietnamese("Còn 300 mét, \(step.instructions)")
                }
            } else if liveDistM <= 85 && liveDistM >= 20 {
                let key = "\(activeStepIndex)_80"
                if lastSpokenStepKey != key {
                    lastSpokenStepKey = key
                    speakVietnamese("Chuẩn bị \(step.instructions)")
                }
            }
        }

        // Auto off-route rerouting (> 75m from polyline, throttled every 12s)
        let offRouteDist = distanceFrom(location: location, to: route.polyline)
        if offRouteDist > 75.0 && Date().timeIntervalSince(lastRerouteTime) >= 12.0 {
            lastRerouteTime = Date()
            showToast("Lệch tuyến — Đang tính lại lộ trình…")
            speakVietnamese("Đang tính lại lộ trình")
            recalculateRouteInPlace(from: location.coordinate, to: dest)
        }
    }

    private func maneuverSymbolName(for instructions: String) -> String {
        let lower = instructions.lowercased()
        if lower.contains("u-turn") || lower.contains("quay đầu") {
            return "arrow.uturn.left"
        } else if lower.contains("left") || lower.contains("trái") {
            return "arrow.turn.up.left"
        } else if lower.contains("right") || lower.contains("phải") {
            return "arrow.turn.up.right"
        }
        return "arrow.up"
    }

    private func updateTurnCard(instructions: String, distM: Int, nextInstructions: String? = nil) {
        let parsed = parseTurnIntent(for: instructions)
        turnIconView.image = UIImage(systemName: parsed.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .bold))
        turnDistLabel.text = distM >= 1000 ? String(format: "%.1f km", Double(distM) / 1000.0) : "\(distM) m"
        turnRoadLabel.text = localizeNavigationTextToVietnamese(instructions)
        rebuildLaneArrows(for: parsed.intent, isMoto: currentNavMode == .motorbike)

        if let next = nextInstructions, !next.isEmpty {
            let nextSym = maneuverSymbolName(for: next)
            nextTurnIconView.image = UIImage(systemName: nextSym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
            nextTurnStrip.isHidden = false
        } else {
            nextTurnStrip.isHidden = true
        }

        if laneGuidanceCard.isHidden {
            laneGuidanceCard.isHidden = false
            updatePipPositionForGuidance()
        }
    }

    private func recalculateRouteInPlace(from origin: CLLocationCoordinate2D, to dest: SavedPlaceItem) {
        let destCoord = CLLocationCoordinate2D(latitude: dest.latitude, longitude: dest.longitude)
        MotorbikeRoutingEngine.shared.calculateRoute(from: origin, to: destCoord, mode: currentNavMode, avoidTolls: AppTheme.avoidTolls, avoidHighways: AppTheme.avoidHighways) { [weak self] newRoute in
            guard let self = self, let newRoute = newRoute else { return }
            self.candidateRoutes = [newRoute]
            self.selectedRouteIndex = 0
            self.activeStepIndex = 0
            self.lastSpokenStepKey = ""
            self.applySelectedRoute(index: 0, fitCamera: false)
        }
    }

    private func distanceFrom(location: CLLocation, to polyline: MKPolyline) -> Double {
        let pts = polyline.points()
        let count = polyline.pointCount
        guard count > 0 else { return 0 }
        let userPt = MKMapPoint(location.coordinate)
        var minDist = Double.greatestFiniteMagnitude
        let step = max(1, count / 80)
        var i = 0
        while i < count {
            let d = userPt.distance(to: pts[i])
            if d < minDist { minDist = d }
            i += step
        }
        return minDist
    }

    private func bestVietnameseVoice() -> AVSpeechSynthesisVoice? {
        let viVoices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix("vi")
        }
        // Prefer Premium > Enhanced > Default so Vietnamese tones sound natural and clear
        if let best = viVoices.sorted(by: { $0.quality.rawValue > $1.quality.rawValue }).first {
            return best
        }
        return AVSpeechSynthesisVoice(language: "vi-VN")
    }

    private func localizeNavigationTextToVietnamese(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // Common Apple MKDirections English phrases -> natural Vietnamese
        let phraseRules: [(String, String)] = [
            ("Make a U-turn", "Quay đầu"),
            ("make a U-turn", "quay đầu"),
            ("Make a sharp left", "Rẽ gắt sang trái"),
            ("Make a sharp right", "Rẽ gắt sang phải"),
            ("Take a sharp left", "Rẽ gắt sang trái"),
            ("Take a sharp right", "Rẽ gắt sang phải"),
            ("Turn sharp left", "Rẽ gắt sang trái"),
            ("Turn sharp right", "Rẽ gắt sang phải"),
            ("Turn slight left", "Chếch sang trái"),
            ("Turn slight right", "Chếch sang phải"),
            ("Slight left", "Chếch sang trái"),
            ("Slight right", "Chếch sang phải"),
            ("Sharp left", "Rẽ gắt sang trái"),
            ("Sharp right", "Rẽ gắt sang phải"),
            ("Turn left", "Rẽ trái"),
            ("Turn right", "Rẽ phải"),
            ("Keep left", "Đi về bên trái"),
            ("Keep right", "Đi về bên phải"),
            ("Merge onto", "Nhập vào"),
            ("Merge", "Nhập làn"),
            ("Continue straight on", "Đi thẳng theo"),
            ("Continue straight", "Đi thẳng"),
            ("Continue on", "Tiếp tục theo"),
            ("Continue", "Tiếp tục"),
            ("Head north on", "Đi về phía bắc theo"),
            ("Head south on", "Đi về phía nam theo"),
            ("Head east on", "Đi về phía đông theo"),
            ("Head west on", "Đi về phía tây theo"),
            ("Head toward", "Đi về hướng"),
            ("Head", "Đi theo hướng"),
            ("Enter the roundabout", "Đi vào vòng xuyến"),
            ("At the roundabout", "Tại vòng xuyến"),
            ("Take the 1st exit", "rẽ ra lối thứ nhất"),
            ("Take the 2nd exit", "rẽ ra lối thứ hai"),
            ("Take the 3rd exit", "rẽ ra lối thứ ba"),
            ("Take the 4th exit", "rẽ ra lối thứ tư"),
            ("Take the exit", "đi vào lối ra"),
            ("take the 1st exit", "rẽ ra lối thứ nhất"),
            ("take the 2nd exit", "rẽ ra lối thứ hai"),
            ("take the 3rd exit", "rẽ ra lối thứ ba"),
            ("take the 4th exit", "rẽ ra lối thứ tư"),
            ("take the exit", "đi vào lối ra"),
            ("Your destination is on the left", "Điểm đến nằm bên trái"),
            ("Your destination is on the right", "Điểm đến nằm bên phải"),
            ("The destination is on the left", "Điểm đến nằm bên trái"),
            ("The destination is on the right", "Điểm đến nằm bên phải"),
            ("You have arrived", "Bạn đã đến nơi"),
            ("Arrive at", "Đến"),
            (" onto ", " vào "),
            (" toward ", " về hướng "),
            (" on the left", " bên trái"),
            (" on the right", " bên phải"),
            (" Street", ""),
            (" St.", ""),
            (" Road", ""),
            (" Rd.", ""),
            (" Alley", " Hẻm"),
            (" Boulevard", ""),
            (" QL.", " Quốc lộ "),
            (" ĐT.", " Đường tỉnh "),
            (" TP.", " Thành phố "),
            (" P.", " Phường "),
            (" Q.", " Quận "),
            (" Đ.", " Đường ")
        ]
        for (en, vi) in phraseRules {
            s = s.replacingOccurrences(of: en, with: vi)
        }
        s = s.replacingOccurrences(of: "km/h", with: "ki lô mét trên giờ")
        s = s.replacingOccurrences(of: "  ", with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func speakVietnamese(_ text: String) {
        guard !isAudioMuted else { return }
        let cleanText = localizeNavigationTextToVietnamese(text)
        guard !cleanText.isEmpty else { return }

        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? audioSession.setActive(true, options: [])

        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        let utt = AVSpeechUtterance(string: cleanText)
        utt.voice = bestVietnameseVoice()
        utt.rate = 0.46
        utt.pitchMultiplier = 1.0
        utt.volume = 1.0
        utt.preUtteranceDelay = 0.04
        utt.postUtteranceDelay = 0.08
        speechSynthesizer.speak(utt)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func updateIdleTimerState() {
        let shouldStayAwake = isNavigating || isAdasMode || TelemetryStore.shared.snapshot.aiCameraActive
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = shouldStayAwake
        }
    }

    // MARK: - Alternate Routes Selection & Rendering
    private func clearAllRouteOverlays() {
        if !routeOverlays.isEmpty {
            mapView.removeOverlays(routeOverlays)
            routeOverlays.removeAll()
        }
        if let old = activeRoutePolyline {
            mapView.removeOverlay(old)
            activeRoutePolyline = nil
        }
    }

    private func applySelectedRoute(index: Int, fitCamera: Bool) {
        guard index >= 0 && index < candidateRoutes.count else { return }
        selectedRouteIndex = index
        let route = candidateRoutes[index]
        activeRoute = route
        liveRemainingDistM = route.distanceM
        liveRemainingSec = route.expectedTravelTimeSec

        renderCandidateRouteOverlays()
        rebuildAlternateRoutePills()

        let km = route.distanceM / 1000.0
        let mins = max(1, Int((route.expectedTravelTimeSec / 60.0).rounded()))
        routeSubLabel.text = String(format: "%.1f km • %dp • %@", km, mins, route.sourceLabel)
        updateIntersectionLaneGuidance(from: route)

        if fitCamera {
            var unionRect = route.polyline.boundingMapRect
            for r in candidateRoutes {
                unionRect = unionRect.union(r.polyline.boundingMapRect)
            }
            let pad = UIEdgeInsets(top: 170, left: 48, bottom: 300, right: 48)
            mapView.setVisibleMapRect(unionRect, edgePadding: pad, animated: true)
        }
    }

    private func renderCandidateRouteOverlays() {
        clearAllRouteOverlays()
        guard !candidateRoutes.isEmpty else { return }

        // Add unselected alternate routes first (underneath), then selected route on top
        var created: [NavRoutePolyline] = []
        for (idx, r) in candidateRoutes.enumerated() where idx != selectedRouteIndex {
            let poly = NavRoutePolyline(points: r.polyline.points(), count: r.polyline.pointCount)
            poly.routeIndex = idx
            poly.isSelected = false
            poly.mode = r.mode
            created.append(poly)
        }
        if selectedRouteIndex < candidateRoutes.count {
            let r = candidateRoutes[selectedRouteIndex]
            let poly = NavRoutePolyline(points: r.polyline.points(), count: r.polyline.pointCount)
            poly.routeIndex = selectedRouteIndex
            poly.isSelected = true
            poly.mode = r.mode
            created.append(poly)
            activeRoutePolyline = poly
        }
        routeOverlays = created
        mapView.addOverlays(created, level: .aboveRoads)
    }

    private func rebuildAlternateRoutePills() {
        altRoutesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let showAlts = candidateRoutes.count > 1 && !isNavigating
        altRoutesStack.isHidden = !showAlts
        routeBannerHeightConstraint?.constant = showAlts ? 136 : 104
        if sheetDetent == .medium { applySheetDetent(.medium, animated: true) }

        if showAlts {
            let baseMins = max(1, Int((candidateRoutes[0].expectedTravelTimeSec / 60.0).rounded()))
            for (idx, r) in candidateRoutes.enumerated() {
                let mins = max(1, Int((r.expectedTravelTimeSec / 60.0).rounded()))
                let delta = mins - baseMins
                let title: String
                if idx == 0 {
                    title = "Nhanh nhất • \(mins)p"
                } else {
                    title = delta > 0 ? "Tuyến \(idx + 1) • +\(delta)p" : "Tuyến \(idx + 1) • \(mins)p"
                }
                let btn = UIButton(type: .system)
                var cfg = UIButton.Configuration.filled()
                cfg.title = title
                cfg.titleLineBreakMode = .byTruncatingTail
                cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 11.5, weight: .bold, rounded: true)
                cfg.cornerStyle = .capsule
                let isSel = (idx == selectedRouteIndex)
                let activeTint = (r.mode == .motorbike) ? AppTheme.accentGreen : AppTheme.accentCyan
                cfg.baseBackgroundColor = isSel ? activeTint.withAlphaComponent(0.22) : AppTheme.subtleBg
                cfg.baseForegroundColor = isSel ? activeTint : AppTheme.textSecondary
                cfg.contentInsets = NSDirectionalEdgeInsets(top: 3, leading: 8, bottom: 3, trailing: 8)
                btn.configuration = cfg
                btn.tag = idx
                btn.addTarget(self, action: #selector(alternateRoutePillTapped(_:)), for: .touchUpInside)
                altRoutesStack.addArrangedSubview(btn)
            }
        }
        UIView.animate(withDuration: 0.22) {
            self.view.layoutIfNeeded()
        }
    }

    @objc private func alternateRoutePillTapped(_ sender: UIButton) {
        applySelectedRoute(index: sender.tag, fitCamera: false)
    }

    @objc private func handleMapTapForAlternateRoute(_ gesture: UITapGestureRecognizer) {
        guard !isNavigating, candidateRoutes.count > 1 else { return }
        let pt = gesture.location(in: mapView)
        let coord = mapView.convert(pt, toCoordinateFrom: mapView)
        let tapLoc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)

        var bestIdx: Int? = nil
        var bestDist = Double.greatestFiniteMagnitude
        for (idx, r) in candidateRoutes.enumerated() {
            let d = distanceFrom(location: tapLoc, to: r.polyline)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        let tapThresholdM = max(45.0, mapView.camera.centerCoordinateDistance * 0.04)
        if let idx = bestIdx, bestDist <= tapThresholdM, idx != selectedRouteIndex {
            applySelectedRoute(index: idx, fitCamera: false)
        }
    }

    // MARK: - Upcoming Turns Sheet, Along-Route Stops & Share ETA
    @objc private func showUpcomingTurnsSheet() {
        guard let route = activeRoute, let dest = activeDestination else { return }
        let vc = UpcomingTurnsViewController(destinationName: dest.name, steps: route.steps, activeStepIndex: activeStepIndex)
        vc.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        vc.onOpenAlongRouteStops = { [weak self] in
            self?.openAlongRouteStopsMenu()
        }
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    @objc private func openAlongRouteStopsMenu() {
        let sheet = UIAlertController(title: "Tìm điểm dừng dọc tuyến", message: "Chọn nhanh điểm dừng gần lộ trình hiện tại", preferredStyle: .actionSheet)
        let options: [(String, String)] = [
            ("Trạm xăng gần đây", "trạm xăng"),
            ("Bãi đỗ xe", "bãi đỗ xe"),
            ("Quán ăn / Cà phê", "quán ăn cà phê"),
            ("Sửa xe / Rửa xe", "sửa xe")
        ]
        for (title, query) in options {
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.presentAlongRouteStops(title: title, query: query)
            })
        }
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = alongRouteBtn
            pop.sourceRect = alongRouteBtn.bounds
        }
        present(sheet, animated: true)
    }

    private func presentAlongRouteStops(title: String, query: String) {
        let center: CLLocationCoordinate2D
        if let userCoord = TelemetryStore.shared.snapshot.currentLocation?.coordinate {
            center = userCoord
        } else if let route = activeRoute {
            center = route.polyline.coordinate
        } else {
            center = mapView.centerCoordinate
        }
        let vc = AlongRouteStopsViewController(query: query, titleText: title, searchCenter: center)
        vc.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        vc.onSelectStop = { [weak self] stop in
            guard let self = self else { return }
            self.stopInAppNavigation(announce: false)
            self.routeTo(item: stop)
            self.showToast("Đã chuyển hướng tới: \(stop.name)")
        }
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(vc, animated: true)
    }

    @objc private func shareCurrentEta() {
        guard let dest = activeDestination else { return }
        let remSec = liveRemainingSec > 0 ? liveRemainingSec : (activeRoute?.expectedTravelTimeSec ?? 300)
        let remDist = liveRemainingDistM > 0 ? liveRemainingDistM : (activeRoute?.distanceM ?? 0)
        let arrivalDate = Date().addingTimeInterval(remSec)
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        let clockStr = fmt.string(from: arrivalDate)
        let kmStr = String(format: "%.1f", remDist / 1000.0)
        let modeStr = (currentNavMode == .motorbike) ? "xe máy" : "ô tô"

        let msg = "Mình đang di chuyển đến \(dest.name) bằng \(modeStr) (còn \(kmStr) km), dự kiến đến lúc \(clockStr)."
        let ac = UIActivityViewController(activityItems: [msg], applicationActivities: nil)
        if let pop = ac.popoverPresentationController {
            pop.sourceView = shareEtaBtn
            pop.sourceRect = shareEtaBtn.bounds
        }
        present(ac, animated: true)
    }

    @objc private func openDrawer() {
        updateTripSummaryLabels(from: TelemetryStore.shared.snapshot)
        drawerBackdrop.isHidden = false
        drawerLeadingConstraint?.constant = 0
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.4, options: [], animations: {
            self.drawerBackdrop.alpha = 1
            self.view.layoutIfNeeded()
        }, completion: nil)
    }

    @objc private func closeDrawer() {
        drawerLeadingConstraint?.constant = -310
        UIView.animate(withDuration: 0.22, animations: {
            self.drawerBackdrop.alpha = 0
            self.view.layoutIfNeeded()
        }, completion: { _ in
            self.drawerBackdrop.isHidden = true
        })
    }

    @objc private func themeChanged() {
        AppTheme.mode = AppThemeMode(rawValue: drawerThemeControl.selectedSegmentIndex) ?? .auto
        applySavedTheme()
    }

    private func styleDrawerVehicleButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.title = VehicleProfileStore.shared.summaryTitle
        cfg.titleLineBreakMode = .byTruncatingTail
        cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13.5, weight: .semibold, rounded: false)
        cfg.image = UIImage(systemName: "car.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        cfg.imagePadding = 8
        cfg.baseBackgroundColor = AppTheme.subtleBg
        cfg.baseForegroundColor = AppTheme.textPrimary
        cfg.cornerStyle = .medium
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        drawerVehicleBtn.configuration = cfg
        drawerVehicleBtn.contentHorizontalAlignment = .leading
        drawerVehicleBtn.layer.borderWidth = 0
        drawerVehicleBtn.layer.cornerRadius = 12
    }

    @objc private func openVehiclePicker() {
        let sheet = UIAlertController(
            title: "Chọn mẫu xe (Cam kính lái → Cản trước)",
            message: "Khoảng cách đầu xe dùng để trừ bù chính xác khoảng cách tới xe phía trước",
            preferredStyle: .actionSheet
        )
        let current = VehicleProfileStore.shared.selectedPreset
        for preset in VehiclePreset.allCases {
            let mark = (preset == current && preset != .custom) ? " ✓" : ""
            sheet.addAction(UIAlertAction(title: preset.specLabel + mark, style: .default) { [weak self] _ in
                if preset == .custom {
                    self?.promptCustomCameraOffset()
                } else {
                    VehicleProfileStore.shared.selectedPreset = preset
                    self?.styleDrawerVehicleButton()
                    self?.showToast("Đã chọn: \(VehicleProfileStore.shared.summaryTitle)")
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = drawerVehicleBtn
            pop.sourceRect = drawerVehicleBtn.bounds
        }
        present(sheet, animated: true)
    }

    private func promptCustomCameraOffset() {
        let alert = UIAlertController(
            title: "Nhập khoảng cách Camera → Cản trước",
            message: "Đo từ vị trí đặt iPhone/cam sau kính lái tới đầu cản trước (0.5 – 3.5 mét)",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.keyboardType = .decimalPad
            tf.placeholder = "Ví dụ: 1.8"
            tf.text = String(format: "%.2f", VehicleProfileStore.shared.cameraToBumperMeters)
        }
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Lưu", style: .default) { [weak self] _ in
            let raw = (alert.textFields?.first?.text ?? "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespacesAndNewlines)
            if let val = Double(raw), val >= 0.5, val <= 3.5 {
                VehicleProfileStore.shared.cameraToBumperMeters = val
                self?.styleDrawerVehicleButton()
                self?.showToast("Đã lưu đầu xe: \(VehicleProfileStore.shared.formattedOffset)")
            } else {
                self?.showToast("Vui lòng nhập từ 0.5 đến 3.5 m")
            }
        })
        present(alert, animated: true)
    }

    @objc private func toggleLaneMarkingsOverlay() {
        AppTheme.showLaneMarkings = drawerLaneMarkingsSwitch.isOn
        syncLaneMarkingOverlays(from: TelemetryStore.shared.snapshot.osmRoadGeometries, force: true)
    }

    @objc private func toggleDrivingPois() {
        AppTheme.showDrivingPOIs = drawerPoisSwitch.isOn
        applyMapConfiguration()
    }

    @objc private func toggleTrafficOverlay() {
        AppTheme.showTraffic = drawerTrafficSwitch.isOn
        applyMapConfiguration()
    }

    private func syncLaneMarkingOverlays(from roads: [OsmRoadGeometry], force: Bool) {
        let roadIds = roads.map { $0.id }
        if !force && roadIds == lastOsmRoadIds { return }
        lastOsmRoadIds = roadIds

        if !laneMarkingOverlays.isEmpty {
            mapView.removeOverlays(laneMarkingOverlays)
            laneMarkingOverlays.removeAll()
        }
        if !structureAnnotations.isEmpty {
            mapView.removeAnnotations(structureAnnotations)
            structureAnnotations.removeAll()
        }
        guard AppTheme.showLaneMarkings, !roads.isEmpty else { return }

        var newOverlays: [LaneMarkingPolyline] = []
        var newBadges: [RoadStructureAnnotation] = []

        // Roads are pre-sorted: Tunnel (-1) -> Ground (0) -> Bridge (+1)
        // Draw centered, zero-drift structural layers so overpasses, underpasses & ramps are unmistakable without line clutter!
        for road in roads {
            guard road.coordinates.count >= 2 else { continue }
            var coords = road.coordinates.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let isRamp = road.highwayType.hasSuffix("_link")

            if road.isTunnel {
                // Hầm chui: dashed purple-indigo underpass corridor
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .tunnelCasing))
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .tunnelDashed))
                appendStructureBadgeIfSpaced(coords: coords, isBridge: false, into: &newBadges)
            } else if road.isBridge {
                // Cầu vượt / đường trên cao: elevated 3-layer deck (outer shadow cuts over lower road + deck + bright cyan center)
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .bridgeShadow))
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .bridgeDeck))
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .bridgeHighlight))
                appendStructureBadgeIfSpaced(coords: coords, isBridge: true, into: &newBadges)
            } else if isRamp {
                // Nhánh rẽ / đường dẫn tại nút giao: clean amber guide line
                newOverlays.append(makeCenterPolyline(coords: &coords, style: .rampGuide))
            } else {
                // Đường mặt đất chính: clean centerline only (zero drifting parallel side-tracks!)
                if !road.isOneWay {
                    let style: LaneMarkingStyle = (road.lanes >= 4 || road.highwayType == "trunk" || road.highwayType == "primary")
                        ? .solidYellowCenter : .dashedYellowCenter
                    newOverlays.append(makeCenterPolyline(coords: &coords, style: style))
                } else if road.lanes >= 2 {
                    newOverlays.append(makeCenterPolyline(coords: &coords, style: .dashedWhiteLane))
                }
            }
        }

        laneMarkingOverlays = newOverlays
        if !laneMarkingOverlays.isEmpty {
            mapView.addOverlays(laneMarkingOverlays, level: .aboveRoads)
        }
        structureAnnotations = newBadges
        if !structureAnnotations.isEmpty {
            mapView.addAnnotations(structureAnnotations)
        }
        // Keep active navigation route rendered on top of all road markings
        if let routePoly = activeRoutePolyline {
            mapView.removeOverlay(routePoly)
            mapView.addOverlay(routePoly, level: .aboveRoads)
        }
    }

    private func makeCenterPolyline(coords: inout [CLLocationCoordinate2D], style: LaneMarkingStyle) -> LaneMarkingPolyline {
        let poly = LaneMarkingPolyline(coordinates: &coords, count: coords.count)
        poly.style = style
        return poly
    }

    private func appendStructureBadgeIfSpaced(coords: [CLLocationCoordinate2D], isBridge: Bool, into list: inout [RoadStructureAnnotation]) {
        guard list.count < 5, !coords.isEmpty else { return }
        let mid = coords[coords.count / 2]
        let midLoc = CLLocation(latitude: mid.latitude, longitude: mid.longitude)
        for existing in list where existing.isBridge == isBridge {
            let exLoc = CLLocation(latitude: existing.coordinate.latitude, longitude: existing.coordinate.longitude)
            if midLoc.distance(from: exLoc) < 130.0 {
                return
            }
        }
        list.append(RoadStructureAnnotation(coordinate: mid, isBridge: isBridge))
    }

    @objc private func toggleLiveActivity() {
        TelemetryStore.shared.setLiveActivityEnabled(drawerLiveSwitch.isOn)
    }

    private func showToast(_ text: String) {
        // Dismiss any active toast cleanly so multiple alerts never pile on top of each other
        if let prev = activeToastView {
            prev.layer.removeAllAnimations()
            prev.removeFromSuperview()
            activeToastView = nil
        }

        let pill = UILabel()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.text = "   \(text)   "
        pill.font = AppleFont.sf(13, weight: .semibold)
        pill.textColor = .white
        pill.textAlignment = .center
        pill.adjustsFontSizeToFitWidth = true
        pill.minimumScaleFactor = 0.80
        pill.backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.94)
        pill.layer.cornerRadius = 17
        pill.layer.borderWidth = 0.8
        pill.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        pill.clipsToBounds = true
        pill.alpha = 0
        pill.transform = CGAffineTransform(translationX: 0, y: -8).scaledBy(x: 0.96, y: 0.96)
        view.addSubview(pill)
        activeToastView = pill

        let drawerOpen = !drawerBackdrop.isHidden
        let horizontalPad: CGFloat = (!drawerOpen && laneGuidanceCard.isHidden) ? 70 : 18
        var constraints: [NSLayoutConstraint] = [
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: horizontalPad),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -horizontalPad),
            pill.heightAnchor.constraint(equalToConstant: 34)
        ]
        if drawerOpen {
            constraints.append(pill.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20))
        } else if !laneGuidanceCard.isHidden {
            constraints.append(pill.topAnchor.constraint(equalTo: laneGuidanceCard.bottomAnchor, constant: 10))
        } else {
            constraints.append(pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14))
        }
        NSLayoutConstraint.activate(constraints)
        UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.84, initialSpringVelocity: 0.5, options: [.allowUserInteraction], animations: {
            pill.alpha = 1
            pill.transform = .identity
        }) { _ in
            UIView.animate(withDuration: 0.24, delay: 1.9, options: [.allowUserInteraction], animations: {
                pill.alpha = 0
                pill.transform = CGAffineTransform(translationX: 0, y: -6)
            }) { [weak self] _ in
                if self?.activeToastView === pill {
                    self?.activeToastView = nil
                }
                pill.removeFromSuperview()
            }
        }
    }

    // MARK: - MKMapViewDelegate
    func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
        if !animated && isNavigating {
            scheduleNavigationAutoRecenter()
        }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        if AppTheme.showLaneMarkings && !isAdasMode {
            OsmRoadDataEngine.shared.fetchViewportRoadsIfNeeded(
                around: mapView.centerCoordinate,
                cameraDistanceM: mapView.camera.centerCoordinateDistance
            )
        }
    }

    func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
        let active = (mode == .follow || mode == .followWithHeading)
        recenterBtn.backgroundColor = active
            ? AppTheme.accentCyan
            : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.90)
    }
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let lanePoly = overlay as? LaneMarkingPolyline {
            let renderer = MKPolylineRenderer(polyline: lanePoly)
            renderer.lineJoin = .round
            let isDark = traitCollection.userInterfaceStyle == .dark
            switch lanePoly.style {
            case .tunnelCasing:
                renderer.strokeColor = isDark
                    ? UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.72)
                    : UIColor(red: 237/255, green: 233/255, blue: 254/255, alpha: 0.85)
                renderer.lineWidth = 7.5
                renderer.lineCap = .round
            case .tunnelDashed:
                renderer.strokeColor = isDark
                    ? UIColor(red: 167/255, green: 139/255, blue: 250/255, alpha: 0.92)
                    : UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.90)
                renderer.lineWidth = 3.2
                renderer.lineDashPattern = [10, 7]
                renderer.lineCap = .butt
            case .bridgeShadow:
                renderer.strokeColor = isDark
                    ? UIColor(red: 2/255, green: 6/255, blue: 23/255, alpha: 0.86)
                    : UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.55)
                renderer.lineWidth = 11.5
                renderer.lineCap = .round
            case .bridgeDeck:
                renderer.strokeColor = isDark
                    ? UIColor(red: 30/255, green: 58/255, blue: 95/255, alpha: 0.96)
                    : UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.96)
                renderer.lineWidth = 7.6
                renderer.lineCap = .round
            case .bridgeHighlight:
                renderer.strokeColor = isDark
                    ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.95)
                    : UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 0.92)
                renderer.lineWidth = 2.0
                renderer.lineCap = .round
            case .rampGuide:
                renderer.strokeColor = isDark
                    ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.88)
                    : UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 0.84)
                renderer.lineWidth = 2.2
                renderer.lineCap = .round
            case .solidYellowCenter:
                renderer.strokeColor = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.84)
                renderer.lineWidth = 1.8
                renderer.lineCap = .round
            case .dashedYellowCenter:
                renderer.strokeColor = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.78)
                renderer.lineWidth = 1.6
                renderer.lineDashPattern = [10, 10]
                renderer.lineCap = .butt
            case .dashedWhiteLane:
                renderer.strokeColor = isDark
                    ? UIColor.white.withAlphaComponent(0.55)
                    : UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.45)
                renderer.lineWidth = 1.2
                renderer.lineDashPattern = [8, 12]
                renderer.lineCap = .butt
            }
            return renderer
        }
        if let navPoly = overlay as? NavRoutePolyline {
            let renderer = MKPolylineRenderer(polyline: navPoly)
            if navPoly.isSelected {
                // Iconic Waze Purple for Car (#7C3AED), Vibrant Emerald for Motorbike (#10B981)
                renderer.strokeColor = (navPoly.mode == .motorbike)
                    ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.96)
                    : UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.96)
                renderer.lineWidth = 8.5
            } else {
                renderer.strokeColor = UIColor(red: 139/255, green: 92/255, blue: 246/255, alpha: 0.42)
                renderer.lineWidth = 5.5
            }
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        if let poly = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: poly)
            renderer.strokeColor = (currentNavMode == .motorbike)
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.96)
                : UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.96)
            renderer.lineWidth = 8.5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is MKUserLocation {
            let id = "WazeChevronPuckView"
            let puck = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? WazeChevronPuckView)
                ?? WazeChevronPuckView(annotation: annotation, reuseIdentifier: id)
            puck.annotation = annotation
            puck.updateHeading(courseDeg: TelemetryStore.shared.snapshot.courseDeg, mapHeadingDeg: mapView.camera.heading)
            return puck
        }

        if let structure = annotation as? RoadStructureAnnotation {
            let id = "RoadStructurePillView"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: structure, reuseIdentifier: id)
            view.annotation = structure
            view.canShowCallout = false
            view.displayPriority = .defaultHigh
            view.collisionMode = .rectangle
            view.subviews.forEach { $0.removeFromSuperview() }

            let pill = UILabel()
            pill.text = structure.isBridge ? "  Cầu vượt  " : "  Hầm chui  "
            pill.font = AppleFont.rounded(10.5, weight: .bold)
            pill.textColor = .white
            pill.backgroundColor = structure.isBridge
                ? UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 0.92)
                : UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.92)
            pill.layer.cornerRadius = 9
            pill.layer.borderWidth = 1
            pill.layer.borderColor = UIColor.white.withAlphaComponent(0.65).cgColor
            pill.clipsToBounds = true
            pill.sizeToFit()
            let w = pill.bounds.width + 6
            let h: CGFloat = 19
            pill.frame = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            pill.textAlignment = .center
            view.frame = CGRect(x: 0, y: 0, width: w, height: h)
            view.addSubview(pill)
            return view
        }

        if let dest = annotation as? DestinationAnnotation {
            let id = "WazeDestinationPinView"
            let pin = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? WazeDestinationPinView)
                ?? WazeDestinationPinView(annotation: dest, reuseIdentifier: id)
            pin.annotation = dest
            return pin
        }

        if let alert = annotation as? RoadAlertAnnotation {
            let id = "WazeAlertBadgeView"
            let badge = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? WazeAlertBadgeView)
                ?? WazeAlertBadgeView(annotation: alert, reuseIdentifier: id)
            badge.annotation = alert
            badge.configure(kind: alert.kind)
            return badge
        }
        return nil
    }
}

// MARK: - Hybrid Vietnam Full-Screen Search Controller (Photon OSM + Apple MapKit, 100% Apple SF Pro)
enum SearchAssignMode {
    case home
    case work
    case favorite
}

final class WazeSearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, MKLocalSearchCompleterDelegate {

    var onSelectPlace: ((SavedPlaceItem) -> Void)?

    private let assignMode: SearchAssignMode?
    private let userCoord: CLLocationCoordinate2D?
    private let initialQuery: String?

    private let backBtn = UIButton(type: .system)
    private let searchField = UITextField()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let completer = MKLocalSearchCompleter()
    private let hybridSearch = HybridSearchEngine()

    private var appleCompletions: [MKLocalSearchCompletion] = []
    private var photonResults: [HybridSearchResult] = []
    private var mergedResults: [HybridSearchResult] = []
    private var displayedPlaces: [SavedPlaceItem] = []
    private var showingSearchResults = false

    init(assignMode: SearchAssignMode?, userCoord: CLLocationCoordinate2D?, initialQuery: String? = nil) {
        self.assignMode = assignMode
        self.userCoord = userCoord
        self.initialQuery = initialQuery
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.sheetBg
        completer.delegate = self
        if let coord = userCoord {
            completer.region = MKCoordinateRegion(center: coord, latitudinalMeters: 30000, longitudinalMeters: 30000)
        }
        setupUI()
        displayedPlaces = PlacesStore.shared.recent
        tableView.reloadData()
        if let q = initialQuery, !q.isEmpty {
            searchField.text = q
            queryChanged()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hybridSearch.cancel()
    }

    private func setupUI() {
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = AppTheme.subtleBg
        bar.layer.cornerRadius = 24
        bar.layer.borderWidth = 1
        bar.layer.borderColor = AppTheme.border.cgColor
        view.addSubview(bar)

        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))?.withRenderingMode(.alwaysTemplate), for: .normal)
        backBtn.tintColor = AppTheme.iconPrimary
        backBtn.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = AppleFont.sf(16, weight: .medium)
        searchField.textColor = AppTheme.textPrimary
        let placeholderText: String
        switch assignMode {
        case .home: placeholderText = "Nhập địa chỉ Nhà của bạn…"
        case .work: placeholderText = "Nhập địa chỉ Cơ quan…"
        case .favorite: placeholderText = "Tìm địa điểm yêu thích để lưu…"
        case .none: placeholderText = "Tìm địa điểm, số nhà, hẻm…"
        }
        searchField.attributedPlaceholder = NSAttributedString(
            string: placeholderText,
            attributes: [.foregroundColor: AppTheme.textSecondary, .font: AppleFont.sf(16, weight: .regular)]
        )
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)

        bar.addSubview(backBtn)
        bar.addSubview(searchField)

        let cats: [(String, String, UIColor)] = [
            ("Đã lưu", "bookmark.fill", UIColor.systemOrange),
            ("Xăng", "fuelpump.fill", AppTheme.accentGreen),
            ("Đồ ăn", "fork.knife", AppTheme.accentCyan),
            ("Đỗ xe", "parkingsign.circle.fill", UIColor.systemBlue)
        ]
        let catStack = UIStackView()
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catStack.axis = .horizontal
        catStack.spacing = 8
        catStack.distribution = .fillEqually
        for (idx, item) in cats.enumerated() {
            let btn = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.title = item.0
            cfg.titleLineBreakMode = .byTruncatingTail
            cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 12, weight: .semibold)
            cfg.baseForegroundColor = AppTheme.textPrimary
            cfg.image = UIImage(systemName: item.1, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))?.withTintColor(item.2, renderingMode: .alwaysOriginal)
            cfg.imagePlacement = .top
            cfg.imagePadding = 6
            btn.configuration = cfg
            btn.backgroundColor = AppTheme.subtleBg
            btn.layer.cornerRadius = 14
            btn.tag = idx
            btn.addTarget(self, action: #selector(categoryTapped(_:)), for: .touchUpInside)
            catStack.addArrangedSubview(btn)
        }
        view.addSubview(catStack)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = AppTheme.sheetBg
        tableView.separatorColor = AppTheme.border
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bar.heightAnchor.constraint(equalToConstant: 46),

            backBtn.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            backBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            backBtn.widthAnchor.constraint(equalToConstant: 36),
            backBtn.heightAnchor.constraint(equalToConstant: 36),

            searchField.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 4),
            searchField.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            catStack.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            catStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            catStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            catStack.heightAnchor.constraint(equalToConstant: 64),

            tableView.topAnchor.constraint(equalTo: catStack.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    @objc private func queryChanged() {
        let q = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            hybridSearch.cancel()
            showingSearchResults = false
            appleCompletions = []
            photonResults = []
            mergedResults = []
            displayedPlaces = PlacesStore.shared.recent
            tableView.reloadData()
        } else {
            showingSearchResults = true
            completer.queryFragment = q
            hybridSearch.searchPhoton(query: q, near: userCoord) { [weak self] osmItems in
                guard let self = self else { return }
                let currentText = (self.searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !currentText.isEmpty else { return }
                self.photonResults = osmItems
                self.rebuildMergedResults()
            }
        }
    }

    private func rebuildMergedResults() {
        var combined: [HybridSearchResult] = []
        var seenTitles = Set<String>()

        // Interleave Photon (OSM Vietnam) and Apple MapKit results, deduplicating by title
        let maxCount = max(photonResults.count, appleCompletions.count)
        for i in 0..<maxCount {
            if i < photonResults.count {
                let p = photonResults[i]
                let key = p.title.lowercased()
                if !seenTitles.contains(key) {
                    seenTitles.insert(key)
                    combined.append(p)
                }
            }
            if i < appleCompletions.count {
                let a = appleCompletions[i]
                let key = a.title.lowercased()
                if !seenTitles.contains(key) {
                    seenTitles.insert(key)
                    combined.append(HybridSearchResult(
                        title: a.title,
                        subtitle: a.subtitle.isEmpty ? "Apple Maps" : a.subtitle,
                        distanceText: nil,
                        coordinate: nil,
                        appleCompletion: a,
                        isOsmSource: false
                    ))
                }
            }
        }

        mergedResults = combined
        tableView.reloadData()
    }

    @objc private func categoryTapped(_ sender: UIButton) {
        switch sender.tag {
        case 0:
            hybridSearch.cancel()
            showingSearchResults = false
            displayedPlaces = PlacesStore.shared.saved
            tableView.reloadData()
        case 1:
            searchPOI("Trạm xăng")
        case 2:
            searchPOI("Quán ăn")
        default:
            searchPOI("Bãi đỗ xe")
        }
    }

    private func searchPOI(_ query: String) {
        searchField.text = query
        queryChanged()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if let firstOsm = mergedResults.first, let coord = firstOsm.coordinate {
            let place = SavedPlaceItem(
                id: UUID().uuidString,
                name: firstOsm.title,
                address: firstOsm.subtitle,
                latitude: coord.latitude,
                longitude: coord.longitude,
                category: "search"
            )
            dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
            return true
        }
        resolveSearch(query: q)
        return true
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        appleCompletions = completer.results
        rebuildMergedResults()
    }

    private func resolveSearch(query: String) {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let coord = userCoord {
            req.region = MKCoordinateRegion(center: coord, latitudinalMeters: 30000, longitudinalMeters: 30000)
        }
        MKLocalSearch(request: req).start { [weak self] resp, _ in
            guard let self = self, let item = resp?.mapItems.first else { return }
            let coord = item.placemark.coordinate
            let place = SavedPlaceItem(
                id: UUID().uuidString,
                name: item.name ?? query,
                address: item.placemark.title ?? query,
                latitude: coord.latitude,
                longitude: coord.longitude,
                category: "search"
            )
            self.dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return showingSearchResults ? mergedResults.count : displayedPlaces.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SearchCell") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "SearchCell")
        cell.backgroundColor = AppTheme.sheetBg
        cell.contentView.backgroundColor = AppTheme.sheetBg
        cell.textLabel?.textColor = AppTheme.textPrimary
        cell.textLabel?.font = AppleFont.sf(15, weight: .semibold)
        cell.detailTextLabel?.textColor = AppTheme.textSecondary
        cell.detailTextLabel?.font = AppleFont.sf(13, weight: .regular)

        if showingSearchResults {
            let item = mergedResults[indexPath.row]
            cell.textLabel?.text = item.title
            if let dist = item.distanceText {
                cell.detailTextLabel?.text = "\(dist) • \(item.subtitle)"
            } else {
                cell.detailTextLabel?.text = item.subtitle
            }
            cell.imageView?.image = UIImage(systemName: item.isOsmSource ? "mappin.circle.fill" : "mappin.and.ellipse")
            cell.imageView?.tintColor = item.isOsmSource ? AppTheme.accentGreen : AppTheme.accentCyan
        } else {
            let item = displayedPlaces[indexPath.row]
            cell.textLabel?.text = item.name
            cell.detailTextLabel?.text = item.address
            cell.imageView?.image = UIImage(systemName: "clock.arrow.circlepath")
            cell.imageView?.tintColor = AppTheme.accentCyan
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if showingSearchResults {
            let item = mergedResults[indexPath.row]
            if let coord = item.coordinate {
                let place = SavedPlaceItem(
                    id: UUID().uuidString,
                    name: item.title,
                    address: item.subtitle,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: "search"
                )
                dismiss(animated: true) {
                    self.onSelectPlace?(place)
                }
            } else if let comp = item.appleCompletion {
                let req = MKLocalSearch.Request(completion: comp)
                MKLocalSearch(request: req).start { [weak self] resp, _ in
                    guard let self = self, let mapItem = resp?.mapItems.first else { return }
                    let coord = mapItem.placemark.coordinate
                    let place = SavedPlaceItem(
                        id: UUID().uuidString,
                        name: mapItem.name ?? comp.title,
                        address: mapItem.placemark.title ?? comp.subtitle,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        category: "search"
                    )
                    self.dismiss(animated: true) {
                        self.onSelectPlace?(place)
                    }
                }
            }
        } else {
            let place = displayedPlaces[indexPath.row]
            dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
        }
    }
}


// MARK: - Saved Places & Favorites Manager (Nhà, Cơ quan & Địa điểm yêu thích)
final class SavedPlacesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    var onSelectNavigate: ((SavedPlaceItem) -> Void)?

    private let userCoord: CLLocationCoordinate2D?
    private let currentRoadName: String
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init(userCoord: CLLocationCoordinate2D?, currentRoadName: String) {
        self.userCoord = userCoord
        self.currentRoadName = currentRoadName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Địa điểm đã lưu"
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Đóng",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus.circle.fill"),
            style: .plain,
            target: self,
            action: #selector(addFavoriteTapped)
        )

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 62
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func addFavoriteTapped() {
        let sheet = UIAlertController(title: "Thêm địa điểm yêu thích", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Tìm địa điểm trên bản đồ", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: .favorite) { item in
                PlacesStore.shared.addFavorite(item)
                self?.tableView.reloadData()
            }
        })
        if let coord = userCoord {
            sheet.addAction(UIAlertAction(title: "Lưu vị trí hiện tại (GPS)", style: .default) { [weak self] _ in
                self?.promptCustomName(title: "Đặt tên địa điểm yêu thích", defaultName: self?.currentRoadName.isEmpty == false ? (self?.currentRoadName ?? "") : "Vị trí hiện tại") { name in
                    let addr = self?.currentRoadName.isEmpty == false
                        ? (self?.currentRoadName ?? "")
                        : String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                    let item = SavedPlaceItem(
                        id: UUID().uuidString,
                        name: name,
                        address: addr,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        category: "favorite"
                    )
                    PlacesStore.shared.addFavorite(item)
                    self?.tableView.reloadData()
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    private func presentPlacePicker(mode: SearchAssignMode, completion: @escaping (SavedPlaceItem) -> Void) {
        let searchVC = WazeSearchViewController(assignMode: mode, userCoord: userCoord)
        searchVC.modalPresentationStyle = .fullScreen
        searchVC.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        searchVC.onSelectPlace = { item in
            completion(item)
        }
        present(searchVC, animated: true)
    }

    private func promptCustomName(title: String, defaultName: String, completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = defaultName
            tf.placeholder = "Nhập tên hiển thị…"
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Lưu", style: .default) { _ in
            let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            completion(text)
        })
        alert.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(alert, animated: true)
    }

    private func showEditHomeOrWork(isHome: Bool) {
        let label = isHome ? "Nhà" : "Cơ quan"
        let current = isHome ? PlacesStore.shared.home : PlacesStore.shared.work
        let sheet = UIAlertController(title: "Chỉnh sửa \(label)", message: current?.address, preferredStyle: .actionSheet)

        sheet.addAction(UIAlertAction(title: "Tìm địa chỉ mới", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: isHome ? .home : .work) { item in
                var updated = item
                if updated.name.isEmpty { updated.name = label }
                if isHome { PlacesStore.shared.home = updated } else { PlacesStore.shared.work = updated }
                self?.tableView.reloadData()
            }
        })

        if let coord = userCoord {
            sheet.addAction(UIAlertAction(title: "Dùng vị trí GPS hiện tại", style: .default) { [weak self] _ in
                let addr = self?.currentRoadName.isEmpty == false
                    ? (self?.currentRoadName ?? "")
                    : String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                let item = SavedPlaceItem(
                    id: isHome ? "home_place" : "work_place",
                    name: label,
                    address: addr,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: isHome ? "home" : "work"
                )
                if isHome { PlacesStore.shared.home = item } else { PlacesStore.shared.work = item }
                self?.tableView.reloadData()
            })
        }

        if let existing = current {
            sheet.addAction(UIAlertAction(title: "Đổi tên hiển thị", style: .default) { [weak self] _ in
                self?.promptCustomName(title: "Đổi tên \(label)", defaultName: existing.name) { newName in
                    var updated = existing
                    updated.name = newName
                    if isHome { PlacesStore.shared.home = updated } else { PlacesStore.shared.work = updated }
                    self?.tableView.reloadData()
                }
            })
            sheet.addAction(UIAlertAction(title: "Xoá địa chỉ \(label)", style: .destructive) { [weak self] _ in
                if isHome { PlacesStore.shared.home = nil } else { PlacesStore.shared.work = nil }
                self?.tableView.reloadData()
            })
        }

        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    private func showEditFavorite(at index: Int) {
        let favs = PlacesStore.shared.saved
        guard index >= 0 && index < favs.count else { return }
        let current = favs[index]
        let sheet = UIAlertController(title: current.name, message: current.address, preferredStyle: .actionSheet)

        sheet.addAction(UIAlertAction(title: "Đổi tên", style: .default) { [weak self] _ in
            self?.promptCustomName(title: "Đổi tên địa điểm", defaultName: current.name) { newName in
                var updated = current
                updated.name = newName
                PlacesStore.shared.updateFavorite(at: index, with: updated)
                self?.tableView.reloadData()
            }
        })
        sheet.addAction(UIAlertAction(title: "Đổi vị trí (Tìm mới)", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: .favorite) { newItem in
                PlacesStore.shared.updateFavorite(at: index, with: newItem)
                self?.tableView.reloadData()
            }
        })
        sheet.addAction(UIAlertAction(title: "Xoá khỏi yêu thích", style: .destructive) { [weak self] _ in
            PlacesStore.shared.removeFavorite(at: index)
            self?.tableView.reloadData()
        })
        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    // MARK: - UITableViewDataSource & Delegate
    func numberOfSections(in tableView: UITableView) -> Int {
        return 2
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 0 ? "Nhà & Cơ quan" : "Địa điểm yêu thích"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 2 }
        let count = PlacesStore.shared.saved.count
        return max(1, count)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.font = AppleFont.sf(15.5, weight: .semibold)
        cell.detailTextLabel?.font = AppleFont.sf(12.5, weight: .regular)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 1

        if indexPath.section == 0 {
            let isHome = (indexPath.row == 0)
            let item = isHome ? PlacesStore.shared.home : PlacesStore.shared.work
            cell.imageView?.image = UIImage(systemName: isHome ? "house.fill" : "briefcase.fill")
            cell.imageView?.tintColor = isHome
                ? UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1)
                : UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
            cell.textLabel?.text = isHome ? (item?.name ?? "Nhà") : (item?.name ?? "Cơ quan")
            cell.detailTextLabel?.text = item?.address ?? "Chưa đặt — Chạm để thêm"

            let editBtn = UIButton(type: .system)
            editBtn.setTitle("Sửa", for: .normal)
            editBtn.titleLabel?.font = AppleFont.sf(13.5, weight: .semibold)
            editBtn.sizeToFit()
            editBtn.tag = isHome ? 100 : 101
            editBtn.addTarget(self, action: #selector(editRowTapped(_:)), for: .touchUpInside)
            cell.accessoryView = editBtn
            return cell
        }

        let favs = PlacesStore.shared.saved
        if favs.isEmpty {
            cell.imageView?.image = UIImage(systemName: "plus.circle.fill")
            cell.imageView?.tintColor = UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1)
            cell.textLabel?.text = "Thêm địa điểm yêu thích"
            cell.detailTextLabel?.text = "Lưu quán quen, nhà người thân, bãi gửi xe…"
            cell.accessoryType = .disclosureIndicator
            return cell
        }

        let item = favs[indexPath.row]
        cell.imageView?.image = UIImage(systemName: "star.fill")
        cell.imageView?.tintColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        cell.textLabel?.text = item.name
        cell.detailTextLabel?.text = item.address

        let editBtn = UIButton(type: .system)
        editBtn.setTitle("Sửa", for: .normal)
        editBtn.titleLabel?.font = AppleFont.sf(13.5, weight: .semibold)
        editBtn.sizeToFit()
        editBtn.tag = 200 + indexPath.row
        editBtn.addTarget(self, action: #selector(editRowTapped(_:)), for: .touchUpInside)
        cell.accessoryView = editBtn
        return cell
    }

    @objc private func editRowTapped(_ sender: UIButton) {
        if sender.tag == 100 {
            showEditHomeOrWork(isHome: true)
        } else if sender.tag == 101 {
            showEditHomeOrWork(isHome: false)
        } else if sender.tag >= 200 {
            showEditFavorite(at: sender.tag - 200)
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let isHome = (indexPath.row == 0)
            if let item = (isHome ? PlacesStore.shared.home : PlacesStore.shared.work) {
                dismiss(animated: true) { [weak self] in
                    self?.onSelectNavigate?(item)
                }
            } else {
                showEditHomeOrWork(isHome: isHome)
            }
            return
        }

        let favs = PlacesStore.shared.saved
        if favs.isEmpty {
            addFavoriteTapped()
            return
        }
        let item = favs[indexPath.row]
        dismiss(animated: true) { [weak self] in
            self?.onSelectNavigate?(item)
        }
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        return indexPath.section == 1 && !PlacesStore.shared.saved.isEmpty
    }

    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete && indexPath.section == 1 {
            PlacesStore.shared.removeFavorite(at: indexPath.row)
            tableView.reloadData()
        }
    }
}
