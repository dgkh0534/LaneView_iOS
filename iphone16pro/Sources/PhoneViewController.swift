import UIKit
import MapKit
import CoreLocation

// MARK: - Unified Light / Dark Theme System (Zero White-on-White Bugs)
enum AppThemeMode: Int {
    case auto = 0
    case light = 1
    case dark = 2

    var title: String {
        switch self {
        case .auto: return "Tự động"
        case .light: return "Sáng"
        case .dark: return "Tối"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .auto: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppTheme {
    private static let modeKey = "lv131_theme_mode"

    static var mode: AppThemeMode {
        get { AppThemeMode(rawValue: UserDefaults.standard.integer(forKey: modeKey)) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    static let cardBg = dynamic(
        light: UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98),
        dark: UIColor(red: 24/255, green: 30/255, blue: 42/255, alpha: 0.96)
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
        light: UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1.0),
        dark: UIColor(red: 56/255, green: 68/255, blue: 90/255, alpha: 1.0)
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

    func toggleSaved(_ item: SavedPlaceItem) -> Bool {
        var list = saved
        if let idx = list.firstIndex(where: { $0.name == item.name }) {
            list.remove(at: idx)
            saved = list
            return false
        } else {
            list.insert(item, at: 0)
            saved = list
            return true
        }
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

// MARK: - Map Annotations (Destination Pin & User-Reported Alerts)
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

// MARK: - Main Phone ViewController (Waze 3D Map + LaneView 3D ADAS + CarPlay Ready)
final class PhoneViewController: UIViewController, MKMapViewDelegate {

    private let mapView = MKMapView()
    private let adasRoadView = AdasRoadView()
    private var isAdasMode = false

    private var telemetryObserver: NSObjectProtocol?
    private var hasCenteredOnRealGPS = false
    private var is3DMode = true
    private var isAudioMuted = false
    private var activeDestination: SavedPlaceItem?
    private var activeRoute: MKRoute?
    private var currentDestAnnotation: DestinationAnnotation?

    // Floating Top Controls
    private let menuBtn = UIButton(type: .system)
    private let adasToggleBtn = UIButton(type: .system)
    private let rightStack = UIStackView()
    private let audioBtn = UIButton(type: .system)
    private let toggle3DBtn = UIButton(type: .system)
    private let zoomInBtn = UIButton(type: .system)
    private let zoomOutBtn = UIButton(type: .system)
    private let laneCountBtn = UIButton(type: .system)

    // Bottom Left HUD
    private let recenterBtn = UIButton(type: .system)
    private let speedCircle = UIView()
    private let speedNumLabel = UILabel()
    private let speedUnitLabel = UILabel()
    private let limitCircle = UIButton(type: .system)

    // Bottom Right Report Alert Button
    private let alertBtn = UIButton(type: .system)

    // Safe Distance Pill
    private let safeDistPill = UIView()
    private let safeDot = UIView()
    private let safeDistLabel = UILabel()
    private let gpsStatusLabel = UILabel()

    // Bottom Sheet
    private let bottomSheet = UIView()
    private let searchTriggerBtn = UIButton(type: .system)
    private let searchPlaceholderLabel = UILabel()
    private let routeBanner = UIView()
    private let routeTitleLabel = UILabel()
    private let routeSubLabel = UILabel()
    private let routeWazeBtn = UIButton(type: .system)
    private let routeClearBtn = UIButton(type: .system)
    private let homeChip = UIButton(type: .system)
    private let workChip = UIButton(type: .system)
    private let addChip = UIButton(type: .system)

    // Menu Drawer
    private let drawerBackdrop = UIView()
    private let drawerPanel = UIView()
    private var drawerLeadingConstraint: NSLayoutConstraint?
    private let drawerGpsLabel = UILabel()
    private let drawerLiveSwitch = UISwitch()
    private let drawerThemeControl = UISegmentedControl(items: ["Tự động", "Sáng", "Tối"])

    override func viewDidLoad() {
        super.viewDidLoad()
        applySavedTheme()
        view.backgroundColor = AppTheme.sheetBg

        setupMap()
        setupAdasView()
        setupTopControls()
        setupBottomHud()
        setupBottomSheet()
        setupDrawer()

        UrbanGpsEngine.shared.start()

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
    }

    deinit {
        adasRoadView.stopAnimation()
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
        [menuBtn, audioBtn, toggle3DBtn, zoomInBtn, zoomOutBtn, laneCountBtn, safeDistPill, homeChip, workChip, addChip].forEach {
            $0.layer.borderColor = borderCG
        }
    }

    // MARK: - 1. Map Setup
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

        let config = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
        config.showsTraffic = true
        mapView.preferredConfiguration = config

        view.addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: view.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // Initial fallback region (Thu Duc / HCMC) until first accurate GPS fix arrives
        let initCoord = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)
        let cam = MKMapCamera(lookingAtCenter: initCoord, fromDistance: 1200, pitch: 45, heading: 0)
        mapView.setCamera(cam, animated: false)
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

    // MARK: - 3. Floating Top Controls (High Contrast in BOTH Light & Dark Modes)
    private func makeFloatingIconButton(symbol: String, size: CGFloat = 46, cornerRadius: CGFloat = 23) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = AppTheme.cardBg
        btn.tintColor = AppTheme.iconPrimary
        btn.layer.cornerRadius = cornerRadius
        btn.layer.borderWidth = 1
        btn.layer.borderColor = AppTheme.border.cgColor
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.16
        btn.layer.shadowRadius = 8
        btn.layer.shadowOffset = CGSize(width: 0, height: 3)

        let cfg = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        let img = UIImage(systemName: symbol, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate)
        btn.setImage(img, for: .normal)
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: size),
            btn.heightAnchor.constraint(equalToConstant: size)
        ])
        return btn
    }

    private func setupTopControls() {
        // Top-left Menu Button
        let menuSymbol = UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .bold))?.withRenderingMode(.alwaysTemplate)
        menuBtn.translatesAutoresizingMaskIntoConstraints = false
        menuBtn.backgroundColor = AppTheme.cardBg
        menuBtn.tintColor = AppTheme.iconPrimary
        menuBtn.setImage(menuSymbol, for: .normal)
        menuBtn.layer.cornerRadius = 15
        menuBtn.layer.borderWidth = 1
        menuBtn.layer.borderColor = AppTheme.border.cgColor
        menuBtn.layer.shadowColor = UIColor.black.cgColor
        menuBtn.layer.shadowOpacity = 0.16
        menuBtn.layer.shadowRadius = 8
        menuBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        menuBtn.addTarget(self, action: #selector(openDrawer), for: .touchUpInside)
        view.addSubview(menuBtn)

        // Top-center ADAS / Bản đồ Mode Toggle Pill
        adasToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        adasToggleBtn.layer.cornerRadius = 22
        adasToggleBtn.layer.shadowColor = UIColor.black.cgColor
        adasToggleBtn.layer.shadowOpacity = 0.18
        adasToggleBtn.layer.shadowRadius = 10
        adasToggleBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        adasToggleBtn.addTarget(self, action: #selector(toggleAdasMode), for: .touchUpInside)
        styleAdasToggleButton()
        view.addSubview(adasToggleBtn)

        // Right-side Map Controls Stack
        configureIconButton(audioBtn, symbol: "speaker.wave.2.fill")
        audioBtn.addTarget(self, action: #selector(toggleAudio), for: .touchUpInside)

        configureTextButton(toggle3DBtn, title: "3D")
        toggle3DBtn.addTarget(self, action: #selector(toggle3DMode), for: .touchUpInside)

        configureIconButton(zoomInBtn, symbol: "plus")
        zoomInBtn.addTarget(self, action: #selector(zoomIn), for: .touchUpInside)

        configureIconButton(zoomOutBtn, symbol: "minus")
        zoomOutBtn.addTarget(self, action: #selector(zoomOut), for: .touchUpInside)

        // ADAS Lane Count Button (shown only in ADAS mode)
        configureTextButton(laneCountBtn, title: "3 làn")
        laneCountBtn.isHidden = true
        laneCountBtn.addTarget(self, action: #selector(cycleAdasLanes), for: .touchUpInside)

        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.axis = .vertical
        rightStack.spacing = 10
        rightStack.alignment = .center
        [audioBtn, toggle3DBtn, zoomInBtn, zoomOutBtn, laneCountBtn].forEach { rightStack.addArrangedSubview($0) }
        view.addSubview(rightStack)

        NSLayoutConstraint.activate([
            menuBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            menuBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            menuBtn.widthAnchor.constraint(equalToConstant: 46),
            menuBtn.heightAnchor.constraint(equalToConstant: 46),

            adasToggleBtn.centerYAnchor.constraint(equalTo: menuBtn.centerYAnchor),
            adasToggleBtn.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            adasToggleBtn.heightAnchor.constraint(equalToConstant: 44),

            rightStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            rightStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14)
        ])
    }

    private func configureIconButton(_ btn: UIButton, symbol: String) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = AppTheme.cardBg
        btn.tintColor = AppTheme.iconPrimary
        btn.layer.cornerRadius = 22
        btn.layer.borderWidth = 1
        btn.layer.borderColor = AppTheme.border.cgColor
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.16
        btn.layer.shadowRadius = 7
        btn.layer.shadowOffset = CGSize(width: 0, height: 3)

        let cfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        btn.setImage(UIImage(systemName: symbol, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate), for: .normal)
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 44),
            btn.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func configureTextButton(_ btn: UIButton, title: String) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = AppTheme.cardBg
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(AppTheme.textPrimary, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
        btn.layer.cornerRadius = 22
        btn.layer.borderWidth = 1
        btn.layer.borderColor = AppTheme.border.cgColor
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.16
        btn.layer.shadowRadius = 7
        btn.layer.shadowOffset = CGSize(width: 0, height: 3)
        NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 44),
            btn.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func styleAdasToggleButton() {
        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        cfg.imagePadding = 7
        let symCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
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

    // MARK: - 4. Bottom HUD (Recenter + Speedometer + VN Speed Limit + Alert + Safe Distance Pill)
    private func setupBottomHud() {
        // Safe Distance Pill (above Bottom Sheet)
        safeDistPill.translatesAutoresizingMaskIntoConstraints = false
        safeDistPill.backgroundColor = AppTheme.cardBg
        safeDistPill.layer.cornerRadius = 22
        safeDistPill.layer.borderWidth = 1
        safeDistPill.layer.borderColor = AppTheme.border.cgColor
        safeDistPill.layer.shadowColor = UIColor.black.cgColor
        safeDistPill.layer.shadowOpacity = 0.14
        safeDistPill.layer.shadowRadius = 10
        safeDistPill.layer.shadowOffset = CGSize(width: 0, height: 3)

        safeDot.translatesAutoresizingMaskIntoConstraints = false
        safeDot.backgroundColor = AppTheme.accentGreen
        safeDot.layer.cornerRadius = 5

        safeDistLabel.translatesAutoresizingMaskIntoConstraints = false
        safeDistLabel.font = .systemFont(ofSize: 15, weight: .bold)
        safeDistLabel.textColor = AppTheme.textPrimary
        safeDistLabel.text = "Khoảng cách tối thiểu —"

        gpsStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        gpsStatusLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        gpsStatusLabel.textColor = AppTheme.textSecondary
        gpsStatusLabel.textAlignment = .right
        gpsStatusLabel.text = "Đang khóa GPS…"

        safeDistPill.addSubview(safeDot)
        safeDistPill.addSubview(safeDistLabel)
        safeDistPill.addSubview(gpsStatusLabel)
        view.addSubview(safeDistPill)

        // Bottom-left Recenter Button
        recenterBtn.translatesAutoresizingMaskIntoConstraints = false
        recenterBtn.backgroundColor = UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.90)
        recenterBtn.tintColor = .white
        recenterBtn.layer.cornerRadius = 23
        let navImg = UIImage(systemName: "location.north.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .bold))?.withRenderingMode(.alwaysTemplate)
        recenterBtn.setImage(navImg, for: .normal)
        recenterBtn.layer.shadowColor = UIColor.black.cgColor
        recenterBtn.layer.shadowOpacity = 0.25
        recenterBtn.layer.shadowRadius = 8
        recenterBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        recenterBtn.addTarget(self, action: #selector(recenterOnGPS), for: .touchUpInside)
        view.addSubview(recenterBtn)

        // Bottom-left Dark Circular Speedometer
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
        speedNumLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .heavy)
        speedNumLabel.textColor = .white
        speedNumLabel.textAlignment = .center
        speedNumLabel.text = "0"

        speedUnitLabel.translatesAutoresizingMaskIntoConstraints = false
        speedUnitLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        speedUnitLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        speedUnitLabel.textAlignment = .center
        speedUnitLabel.text = "km/h"

        speedCircle.addSubview(speedNumLabel)
        speedCircle.addSubview(speedUnitLabel)
        view.addSubview(speedCircle)

        // Overlapping VN Red-Ringed Speed Limit Circle (tap to cycle 50/60/80/100/120)
        limitCircle.translatesAutoresizingMaskIntoConstraints = false
        limitCircle.backgroundColor = .white
        limitCircle.setTitle("60", for: .normal)
        limitCircle.setTitleColor(.black, for: .normal)
        limitCircle.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 14, weight: .black)
        limitCircle.layer.cornerRadius = 19
        limitCircle.layer.borderWidth = 4
        limitCircle.layer.borderColor = AppTheme.accentRed.cgColor
        limitCircle.layer.shadowColor = UIColor.black.cgColor
        limitCircle.layer.shadowOpacity = 0.22
        limitCircle.layer.shadowRadius = 6
        limitCircle.layer.shadowOffset = CGSize(width: 0, height: 2)
        limitCircle.addTarget(self, action: #selector(cycleSpeedLimit), for: .touchUpInside)
        view.addSubview(limitCircle)

        // Bottom-right Yellow Waze Report Alert Button
        alertBtn.translatesAutoresizingMaskIntoConstraints = false
        alertBtn.backgroundColor = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1.0)
        alertBtn.tintColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0)
        alertBtn.layer.cornerRadius = 18
        let warnImg = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .bold))?.withRenderingMode(.alwaysTemplate)
        alertBtn.setImage(warnImg, for: .normal)
        alertBtn.layer.shadowColor = UIColor.black.cgColor
        alertBtn.layer.shadowOpacity = 0.22
        alertBtn.layer.shadowRadius = 8
        alertBtn.layer.shadowOffset = CGSize(width: 0, height: 3)
        alertBtn.addTarget(self, action: #selector(reportAlertTapped), for: .touchUpInside)
        view.addSubview(alertBtn)

        NSLayoutConstraint.activate([
            safeDot.leadingAnchor.constraint(equalTo: safeDistPill.leadingAnchor, constant: 14),
            safeDot.centerYAnchor.constraint(equalTo: safeDistPill.centerYAnchor),
            safeDot.widthAnchor.constraint(equalToConstant: 10),
            safeDot.heightAnchor.constraint(equalToConstant: 10),

            safeDistLabel.leadingAnchor.constraint(equalTo: safeDot.trailingAnchor, constant: 10),
            safeDistLabel.centerYAnchor.constraint(equalTo: safeDistPill.centerYAnchor),

            gpsStatusLabel.trailingAnchor.constraint(equalTo: safeDistPill.trailingAnchor, constant: -14),
            gpsStatusLabel.centerYAnchor.constraint(equalTo: safeDistPill.centerYAnchor),
            gpsStatusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: safeDistLabel.trailingAnchor, constant: 8),

            speedCircle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            speedCircle.bottomAnchor.constraint(equalTo: safeDistPill.topAnchor, constant: -12),
            speedCircle.widthAnchor.constraint(equalToConstant: 70),
            speedCircle.heightAnchor.constraint(equalToConstant: 70),

            speedNumLabel.centerXAnchor.constraint(equalTo: speedCircle.centerXAnchor),
            speedNumLabel.centerYAnchor.constraint(equalTo: speedCircle.centerYAnchor, constant: -7),
            speedUnitLabel.centerXAnchor.constraint(equalTo: speedCircle.centerXAnchor),
            speedUnitLabel.topAnchor.constraint(equalTo: speedNumLabel.bottomAnchor, constant: -2),

            limitCircle.widthAnchor.constraint(equalToConstant: 38),
            limitCircle.heightAnchor.constraint(equalToConstant: 38),
            limitCircle.leadingAnchor.constraint(equalTo: speedCircle.trailingAnchor, constant: -18),
            limitCircle.topAnchor.constraint(equalTo: speedCircle.topAnchor, constant: -6),

            recenterBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            recenterBtn.bottomAnchor.constraint(equalTo: speedCircle.topAnchor, constant: -12),
            recenterBtn.widthAnchor.constraint(equalToConstant: 46),
            recenterBtn.heightAnchor.constraint(equalToConstant: 46),

            alertBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            alertBtn.bottomAnchor.constraint(equalTo: safeDistPill.topAnchor, constant: -14),
            alertBtn.widthAnchor.constraint(equalToConstant: 56),
            alertBtn.heightAnchor.constraint(equalToConstant: 56)
        ])
    }

    // MARK: - 5. Bottom Sheet ("Bạn muốn đi đâu?" + Route Banner + Nhà / Cơ quan / + Mới)
    private func setupBottomSheet() {
        bottomSheet.translatesAutoresizingMaskIntoConstraints = false
        bottomSheet.backgroundColor = AppTheme.sheetBg
        bottomSheet.layer.cornerRadius = 26
        bottomSheet.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bottomSheet.layer.shadowColor = UIColor.black.cgColor
        bottomSheet.layer.shadowOpacity = 0.16
        bottomSheet.layer.shadowRadius = 16
        bottomSheet.layer.shadowOffset = CGSize(width: 0, height: -4)
        view.addSubview(bottomSheet)

        let handle = UIView()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.backgroundColor = AppTheme.textSecondary.withAlphaComponent(0.4)
        handle.layer.cornerRadius = 2.5
        bottomSheet.addSubview(handle)

        // Search Pill Trigger
        searchTriggerBtn.translatesAutoresizingMaskIntoConstraints = false
        searchTriggerBtn.backgroundColor = AppTheme.subtleBg
        searchTriggerBtn.layer.cornerRadius = 24
        searchTriggerBtn.addTarget(self, action: #selector(openSearch), for: .touchUpInside)

        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.tintColor = AppTheme.textSecondary

        searchPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        searchPlaceholderLabel.text = "Bạn muốn đi đâu?"
        searchPlaceholderLabel.font = .systemFont(ofSize: 16, weight: .medium)
        searchPlaceholderLabel.textColor = AppTheme.textSecondary

        searchTriggerBtn.addSubview(searchIcon)
        searchTriggerBtn.addSubview(searchPlaceholderLabel)
        bottomSheet.addSubview(searchTriggerBtn)

        // Active Route Banner (Hidden until user routes to a destination)
        routeBanner.translatesAutoresizingMaskIntoConstraints = false
        routeBanner.backgroundColor = AppTheme.routeBannerBg
        routeBanner.layer.cornerRadius = 16
        routeBanner.isHidden = true

        routeTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        routeTitleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        routeTitleLabel.textColor = AppTheme.textPrimary

        routeSubLabel.translatesAutoresizingMaskIntoConstraints = false
        routeSubLabel.font = .systemFont(ofSize: 12, weight: .medium)
        routeSubLabel.textColor = AppTheme.textSecondary

        var wazeCfg = UIButton.Configuration.filled()
        wazeCfg.title = "Waze"
        wazeCfg.cornerStyle = .capsule
        wazeCfg.baseBackgroundColor = AppTheme.accentCyan
        wazeCfg.baseForegroundColor = .white
        wazeCfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        routeWazeBtn.configuration = wazeCfg
        routeWazeBtn.translatesAutoresizingMaskIntoConstraints = false
        routeWazeBtn.addTarget(self, action: #selector(openInExternalWaze), for: .touchUpInside)

        routeClearBtn.translatesAutoresizingMaskIntoConstraints = false
        routeClearBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        routeClearBtn.tintColor = AppTheme.textSecondary
        routeClearBtn.addTarget(self, action: #selector(clearActiveRoute), for: .touchUpInside)

        routeBanner.addSubview(routeTitleLabel)
        routeBanner.addSubview(routeSubLabel)
        routeBanner.addSubview(routeWazeBtn)
        routeBanner.addSubview(routeClearBtn)

        // Quick Shortcut Chips (Nhà / Cơ quan / + Mới)
        configureChip(homeChip, title: "Nhà", symbol: "house.fill", iconColor: UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1))
        homeChip.addTarget(self, action: #selector(goHomeTapped), for: .touchUpInside)

        configureChip(workChip, title: "Cơ quan", symbol: "briefcase.fill", iconColor: UIColor(red: 180/255, green: 83/255, blue: 9/255, alpha: 1))
        workChip.addTarget(self, action: #selector(goWorkTapped), for: .touchUpInside)

        configureChip(addChip, title: "Mới", symbol: "plus", iconColor: AppTheme.accentCyan)
        addChip.addTarget(self, action: #selector(openSearch), for: .touchUpInside)

        let chipRow = UIStackView(arrangedSubviews: [homeChip, workChip, addChip])
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        chipRow.axis = .horizontal
        chipRow.spacing = 10
        chipRow.distribution = .fillEqually

        let sheetStack = UIStackView(arrangedSubviews: [searchTriggerBtn, routeBanner, chipRow])
        sheetStack.translatesAutoresizingMaskIntoConstraints = false
        sheetStack.axis = .vertical
        sheetStack.spacing = 12
        bottomSheet.addSubview(sheetStack)

        NSLayoutConstraint.activate([
            safeDistPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            safeDistPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            safeDistPill.bottomAnchor.constraint(equalTo: bottomSheet.topAnchor, constant: -10),
            safeDistPill.heightAnchor.constraint(equalToConstant: 44),

            bottomSheet.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomSheet.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomSheet.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            handle.topAnchor.constraint(equalTo: bottomSheet.topAnchor, constant: 10),
            handle.centerXAnchor.constraint(equalTo: bottomSheet.centerXAnchor),
            handle.widthAnchor.constraint(equalToConstant: 40),
            handle.heightAnchor.constraint(equalToConstant: 5),

            searchTriggerBtn.heightAnchor.constraint(equalToConstant: 48),
            searchIcon.leadingAnchor.constraint(equalTo: searchTriggerBtn.leadingAnchor, constant: 16),
            searchIcon.centerYAnchor.constraint(equalTo: searchTriggerBtn.centerYAnchor),
            searchPlaceholderLabel.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            searchPlaceholderLabel.centerYAnchor.constraint(equalTo: searchTriggerBtn.centerYAnchor),

            routeBanner.heightAnchor.constraint(equalToConstant: 58),
            routeTitleLabel.leadingAnchor.constraint(equalTo: routeBanner.leadingAnchor, constant: 14),
            routeTitleLabel.topAnchor.constraint(equalTo: routeBanner.topAnchor, constant: 10),
            routeTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: routeWazeBtn.leadingAnchor, constant: -8),
            routeSubLabel.leadingAnchor.constraint(equalTo: routeTitleLabel.leadingAnchor),
            routeSubLabel.topAnchor.constraint(equalTo: routeTitleLabel.bottomAnchor, constant: 2),
            routeSubLabel.trailingAnchor.constraint(lessThanOrEqualTo: routeWazeBtn.leadingAnchor, constant: -8),
            routeClearBtn.trailingAnchor.constraint(equalTo: routeBanner.trailingAnchor, constant: -10),
            routeClearBtn.centerYAnchor.constraint(equalTo: routeBanner.centerYAnchor),
            routeWazeBtn.trailingAnchor.constraint(equalTo: routeClearBtn.leadingAnchor, constant: -6),
            routeWazeBtn.centerYAnchor.constraint(equalTo: routeBanner.centerYAnchor),

            chipRow.heightAnchor.constraint(equalToConstant: 44),

            sheetStack.topAnchor.constraint(equalTo: handle.bottomAnchor, constant: 12),
            sheetStack.leadingAnchor.constraint(equalTo: bottomSheet.leadingAnchor, constant: 16),
            sheetStack.trailingAnchor.constraint(equalTo: bottomSheet.trailingAnchor, constant: -16),
            sheetStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10)
        ])
    }

    private func configureChip(_ btn: UIButton, title: String, symbol: String, iconColor: UIColor) {
        var cfg = UIButton.Configuration.plain()
        cfg.title = title
        cfg.baseForegroundColor = AppTheme.textPrimary
        let symCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        cfg.image = UIImage(systemName: symbol, withConfiguration: symCfg)?.withTintColor(iconColor, renderingMode: .alwaysOriginal)
        cfg.imagePadding = 6
        btn.configuration = cfg
        btn.backgroundColor = AppTheme.cardBg
        btn.layer.cornerRadius = 14
        btn.layer.borderWidth = 1
        btn.layer.borderColor = AppTheme.border.cgColor
    }

    // MARK: - 6. Slide-Out Menu Drawer (Zero 64 km/h Demo Mode! Theme Switch + ADAS + Dynamic Island)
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

        let titleLbl = UILabel()
        titleLbl.text = "LaneView Pro"
        titleLbl.font = .systemFont(ofSize: 22, weight: .heavy)
        titleLbl.textColor = AppTheme.textPrimary

        let verLbl = UILabel()
        verLbl.text = "v1.3.1 • iPhone 16 Pro & CarPlay"
        verLbl.font = .systemFont(ofSize: 13, weight: .medium)
        verLbl.textColor = AppTheme.textSecondary

        drawerGpsLabel.text = "Đang khóa GPS…"
        drawerGpsLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        drawerGpsLabel.textColor = AppTheme.accentGreen

        // Theme Row
        let themeTitle = UILabel()
        themeTitle.text = "Giao diện Sáng / Tối"
        themeTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        themeTitle.textColor = AppTheme.textPrimary
        drawerThemeControl.selectedSegmentIndex = AppTheme.mode.rawValue
        drawerThemeControl.addTarget(self, action: #selector(themeChanged), for: .valueChanged)

        // Dynamic Island Row
        let liveRow = UIStackView()
        liveRow.axis = .horizontal
        liveRow.alignment = .center
        let liveLbl = UILabel()
        liveLbl.text = "Dynamic Island / Live Activity"
        liveLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        liveLbl.textColor = AppTheme.textPrimary
        drawerLiveSwitch.onTintColor = AppTheme.accentCyan
        drawerLiveSwitch.addTarget(self, action: #selector(toggleLiveActivity), for: .valueChanged)
        liveRow.addArrangedSubview(liveLbl)
        liveRow.addArrangedSubview(drawerLiveSwitch)

        // ADAS Quick Action Button
        let adasMenuBtn = UIButton(type: .system)
        var adasCfg = UIButton.Configuration.filled()
        adasCfg.title = "Mở chế độ ADAS 3D LaneView"
        adasCfg.image = UIImage(systemName: "car.rear.waves.up.fill")
        adasCfg.imagePadding = 8
        adasCfg.baseBackgroundColor = AppTheme.accentCyan
        adasCfg.baseForegroundColor = .white
        adasCfg.cornerStyle = .large
        adasMenuBtn.configuration = adasCfg
        adasMenuBtn.addTarget(self, action: #selector(openAdasFromMenu), for: .touchUpInside)

        // CarPlay Note
        let cpNote = UILabel()
        cpNote.text = "CarPlay tự động hiển thị tối giản chỉ gồm Tốc độ (km/h) & Khoảng cách tối thiểu (m), không logo."
        cpNote.font = .systemFont(ofSize: 12, weight: .regular)
        cpNote.textColor = AppTheme.textSecondary
        cpNote.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [titleLbl, verLbl, drawerGpsLabel, themeTitle, drawerThemeControl, liveRow, adasMenuBtn, cpNote])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(4, after: titleLbl)
        stack.setCustomSpacing(20, after: drawerGpsLabel)
        stack.setCustomSpacing(8, after: themeTitle)
        drawerPanel.addSubview(stack)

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

            stack.topAnchor.constraint(equalTo: drawerPanel.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: drawerPanel.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: drawerPanel.trailingAnchor, constant: -20),
            adasMenuBtn.heightAnchor.constraint(equalToConstant: 46)
        ])
    }

    // MARK: - Telemetry & GPS Sync
    private func refreshTelemetryUI() {
        let snap = TelemetryStore.shared.snapshot
        let speed = snap.speedKmh ?? 0
        let limit = snap.speedLimitKmh
        let minSafe = SafeDistanceCalc.minSafeDistanceM(for: snap.speedKmh)

        speedNumLabel.text = "\(speed)"
        limitCircle.setTitle("\(limit)", for: .normal)
        let overspeed = speed > limit && speed > 0
        speedCircle.layer.borderColor = overspeed
            ? AppTheme.accentRed.cgColor
            : UIColor.white.withAlphaComponent(0.18).cgColor

        if let m = minSafe {
            safeDistLabel.text = "Khoảng cách tối thiểu \(m) m"
        } else {
            safeDistLabel.text = "Khoảng cách tối thiểu 10 m"
        }

        safeDot.backgroundColor = snap.hasValidGpsFix ? (overspeed ? AppTheme.accentRed : AppTheme.accentGreen) : UIColor.systemOrange
        gpsStatusLabel.text = snap.gpsDetail
        drawerGpsLabel.text = snap.gpsDetail
        drawerLiveSwitch.isOn = snap.liveActivityRunning

        // Auto-center once on first accurate live GPS fix
        if !hasCenteredOnRealGPS, let loc = snap.currentLocation, loc.horizontalAccuracy <= 40 {
            hasCenteredOnRealGPS = true
            let cam = MKMapCamera(
                lookingAtCenter: loc.coordinate,
                fromDistance: 650,
                pitch: is3DMode ? 48 : 0,
                heading: max(0, snap.courseDeg)
            )
            mapView.setCamera(cam, animated: true)
        }
    }

    // MARK: - Actions
    @objc private func toggleAdasMode() {
        isAdasMode.toggle()
        styleAdasToggleButton()

        // Toggle map vs ADAS controls
        toggle3DBtn.isHidden = isAdasMode
        zoomInBtn.isHidden = isAdasMode
        zoomOutBtn.isHidden = isAdasMode
        recenterBtn.isHidden = isAdasMode
        laneCountBtn.isHidden = !isAdasMode

        if isAdasMode {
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
        }
    }

    @objc private func openAdasFromMenu() {
        closeDrawer()
        if !isAdasMode {
            toggleAdasMode()
        }
    }

    @objc private func cycleAdasLanes() {
        let next = adasRoadView.laneCount >= 5 ? 2 : adasRoadView.laneCount + 1
        adasRoadView.laneCount = next
        laneCountBtn.setTitle("\(next) làn", for: .normal)
    }

    @objc private func cycleSpeedLimit() {
        TelemetryStore.shared.cycleSpeedLimit()
    }

    @objc private func toggleAudio() {
        isAudioMuted.toggle()
        let sym = isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        let cfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        audioBtn.setImage(UIImage(systemName: sym, withConfiguration: cfg)?.withRenderingMode(.alwaysTemplate), for: .normal)
        audioBtn.tintColor = isAudioMuted ? AppTheme.accentRed : AppTheme.iconPrimary
    }

    @objc private func toggle3DMode() {
        is3DMode.toggle()
        toggle3DBtn.setTitle(is3DMode ? "3D" : "2D", for: .normal)
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.pitch = is3DMode ? 48 : 0
        mapView.setCamera(cam, animated: true)
    }

    @objc private func zoomIn() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = max(140, cam.centerCoordinateDistance * 0.58)
        mapView.setCamera(cam, animated: true)
    }

    @objc private func zoomOut() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(50000, cam.centerCoordinateDistance * 1.65)
        mapView.setCamera(cam, animated: true)
    }

    @objc private func recenterOnGPS() {
        UrbanGpsEngine.shared.requestFreshLocation()
        guard let coord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.location?.coordinate else {
            showToast("Đang chờ tín hiệu GPS…")
            return
        }
        let heading = max(0, TelemetryStore.shared.snapshot.courseDeg)
        let cam = MKMapCamera(lookingAtCenter: coord, fromDistance: 520, pitch: is3DMode ? 48 : 0, heading: heading)
        mapView.setCamera(cam, animated: true)
        mapView.setUserTrackingMode(is3DMode ? .followWithHeading : .follow, animated: true)
    }

    @objc private func reportAlertTapped() {
        let sheet = UIAlertController(title: "Báo cảnh báo tại vị trí hiện tại", message: "Ghim lên bản đồ tại vị trí GPS của bạn", preferredStyle: .actionSheet)
        let kinds: [RoadAlertKind] = [.speedCam, .trafficLight, .roadwork, .congestion]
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
        presentSearch(assignMode: nil)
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

    private func presentSearch(assignMode: SearchAssignMode?) {
        let vc = WazeSearchViewController(assignMode: assignMode, userCoord: TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.coordinate)
        vc.modalPresentationStyle = .fullScreen
        vc.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        vc.onSelectPlace = { [weak self] item in
            guard let self = self else { return }
            if let mode = assignMode {
                if mode == .home { PlacesStore.shared.home = item }
                if mode == .work { PlacesStore.shared.work = item }
            }
            PlacesStore.shared.addRecent(item)
            self.routeTo(item: item)
        }
        present(vc, animated: true)
    }

    // MARK: - Routing + Destination Pin Icon
    private func routeTo(item: SavedPlaceItem) {
        if isAdasMode { toggleAdasMode() }
        activeDestination = item

        let destCoord = CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude)

        // 1. Always show a crisp Destination Pin Icon immediately
        if let old = currentDestAnnotation {
            mapView.removeAnnotation(old)
        }
        let destPin = DestinationAnnotation(coordinate: destCoord, title: item.name, subtitle: item.address)
        currentDestAnnotation = destPin
        mapView.addAnnotation(destPin)

        // 2. Compute route from real live GPS location
        let originCoord = TelemetryStore.shared.snapshot.currentLocation?.coordinate ?? mapView.userLocation.location?.coordinate
        mapView.removeOverlays(mapView.overlays)

        routeBanner.isHidden = false
        routeTitleLabel.text = item.name
        routeSubLabel.text = "Đang tính lộ trình…"

        guard let origin = originCoord else {
            routeSubLabel.text = item.address
            let cam = MKMapCamera(lookingAtCenter: destCoord, fromDistance: 900, pitch: is3DMode ? 45 : 0, heading: 0)
            mapView.setCamera(cam, animated: true)
            return
        }

        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destCoord))
        req.transportType = .automobile

        MKDirections(request: req).calculate { [weak self] resp, _ in
            guard let self = self else { return }
            if let route = resp?.routes.first {
                self.activeRoute = route
                self.mapView.addOverlay(route.polyline, level: .aboveRoads)
                let km = route.distance / 1000.0
                let mins = max(1, Int((route.expectedTravelTime / 60.0).rounded()))
                self.routeSubLabel.text = String(format: "%.1f km • %d phút", km, mins)

                let pad = UIEdgeInsets(top: 110, left: 48, bottom: 260, right: 48)
                self.mapView.setVisibleMapRect(route.polyline.boundingMapRect, edgePadding: pad, animated: true)
            } else {
                self.routeSubLabel.text = item.address
                let cam = MKMapCamera(lookingAtCenter: destCoord, fromDistance: 900, pitch: self.is3DMode ? 45 : 0, heading: 0)
                self.mapView.setCamera(cam, animated: true)
            }
        }
    }

    @objc private func clearActiveRoute() {
        activeDestination = nil
        activeRoute = nil
        mapView.removeOverlays(mapView.overlays)
        if let pin = currentDestAnnotation {
            mapView.removeAnnotation(pin)
            currentDestAnnotation = nil
        }
        routeBanner.isHidden = true
    }

    @objc private func openInExternalWaze() {
        guard let dest = activeDestination else { return }
        if let url = URL(string: "waze://?ll=\(dest.latitude),\(dest.longitude)&navigate=yes"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else if let appleUrl = URL(string: "http://maps.apple.com/?daddr=\(dest.latitude),\(dest.longitude)&dirflg=d") {
            UIApplication.shared.open(appleUrl)
        }
    }

    @objc private func openDrawer() {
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

    @objc private func toggleLiveActivity() {
        TelemetryStore.shared.toggleLiveActivity()
    }

    private func showToast(_ text: String) {
        let pill = UILabel()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.text = "  \(text)  "
        pill.font = .systemFont(ofSize: 13, weight: .bold)
        pill.textColor = .white
        pill.backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.92)
        pill.layer.cornerRadius = 16
        pill.clipsToBounds = true
        pill.alpha = 0
        view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.topAnchor.constraint(equalTo: adasToggleBtn.bottomAnchor, constant: 12),
            pill.heightAnchor.constraint(equalToConstant: 32)
        ])
        UIView.animate(withDuration: 0.2, animations: { pill.alpha = 1 }) { _ in
            UIView.animate(withDuration: 0.25, delay: 1.8, options: [], animations: { pill.alpha = 0 }) { _ in
                pill.removeFromSuperview()
            }
        }
    }

    // MARK: - MKMapViewDelegate
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let poly = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: poly)
            renderer.strokeColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 0.95)
            renderer.lineWidth = 7.5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is MKUserLocation { return nil }

        // 1. High-Contrast Destination Pin Icon
        if let dest = annotation as? DestinationAnnotation {
            let id = "DestinationPinView"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: dest, reuseIdentifier: id)
            view.annotation = dest
            view.markerTintColor = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1.0)
            view.glyphImage = UIImage(systemName: "flag.fill")
            view.glyphTintColor = .white
            view.titleVisibility = .visible
            view.subtitleVisibility = .adaptive
            view.displayPriority = .required
            view.zPriority = .max
            view.canShowCallout = true
            return view
        }

        // 2. User-Reported Road Alerts
        if let alert = annotation as? RoadAlertAnnotation {
            let id = "RoadAlertPinView"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: alert, reuseIdentifier: id)
            view.annotation = alert
            view.canShowCallout = true
            view.displayPriority = .defaultHigh
            switch alert.kind {
            case .speedCam:
                view.markerTintColor = UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 1)
                view.glyphImage = UIImage(systemName: "camera.metering.center.weighted")
            case .trafficLight:
                view.markerTintColor = UIColor(red: 234/255, green: 88/255, blue: 12/255, alpha: 1)
                view.glyphImage = UIImage(systemName: "light.beacon.max.fill")
            case .roadwork:
                view.markerTintColor = UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
                view.glyphImage = UIImage(systemName: "exclamationmark.triangle.fill")
            case .congestion:
                view.markerTintColor = AppTheme.accentRed
                view.glyphImage = UIImage(systemName: "car.2.fill")
            }
            view.glyphTintColor = .white
            return view
        }
        return nil
    }
}

// MARK: - Waze-Style Full-Screen Search Controller (Synced Light/Dark Theme)
enum SearchAssignMode {
    case home
    case work
}

final class WazeSearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, MKLocalSearchCompleterDelegate {

    var onSelectPlace: ((SavedPlaceItem) -> Void)?

    private let assignMode: SearchAssignMode?
    private let userCoord: CLLocationCoordinate2D?

    private let backBtn = UIButton(type: .system)
    private let searchField = UITextField()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let completer = MKLocalSearchCompleter()

    private var completions: [MKLocalSearchCompletion] = []
    private var displayedPlaces: [SavedPlaceItem] = []
    private var showingCompletions = false

    init(assignMode: SearchAssignMode?, userCoord: CLLocationCoordinate2D?) {
        self.assignMode = assignMode
        self.userCoord = userCoord
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.sheetBg
        completer.delegate = self
        if let coord = userCoord {
            completer.region = MKCoordinateRegion(center: coord, latitudinalMeters: 25000, longitudinalMeters: 25000)
        }
        setupUI()
        displayedPlaces = PlacesStore.shared.recent
        tableView.reloadData()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
    }

    private func setupUI() {
        // Top Search Bar Container
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = AppTheme.subtleBg
        bar.layer.cornerRadius = 24
        view.addSubview(bar)

        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold))?.withRenderingMode(.alwaysTemplate), for: .normal)
        backBtn.tintColor = AppTheme.iconPrimary
        backBtn.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = .systemFont(ofSize: 16, weight: .medium)
        searchField.textColor = AppTheme.textPrimary
        let placeholderText: String
        switch assignMode {
        case .home: placeholderText = "Nhập địa chỉ Nhà của bạn…"
        case .work: placeholderText = "Nhập địa chỉ Cơ quan…"
        case .none: placeholderText = "Bạn muốn đi đâu?"
        }
        searchField.attributedPlaceholder = NSAttributedString(
            string: placeholderText,
            attributes: [.foregroundColor: AppTheme.textSecondary]
        )
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)

        bar.addSubview(backBtn)
        bar.addSubview(searchField)

        // Category Quick Row (Đã lưu / Xăng / Đồ ăn / Bãi đỗ xe)
        let cats: [(String, String, UIColor, String)] = [
            ("Đã lưu", "bookmark.fill", UIColor.systemOrange, "saved"),
            ("Xăng", "fuelpump.fill", AppTheme.accentGreen, "Trạm xăng"),
            ("Đồ ăn", "fork.knife", AppTheme.accentCyan, "Quán ăn"),
            ("Bãi đỗ xe", "parkingsign.circle.fill", UIColor.systemBlue, "Bãi đỗ xe")
        ]
        let catStack = UIStackView()
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catStack.axis = .horizontal
        catStack.spacing = 10
        catStack.distribution = .fillEqually
        for (idx, item) in cats.enumerated() {
            let btn = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.title = item.0
            cfg.baseForegroundColor = AppTheme.textPrimary
            cfg.image = UIImage(systemName: item.1, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))?.withTintColor(item.2, renderingMode: .alwaysOriginal)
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

        // Results Table (Strictly Synced to AppTheme!)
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
            bar.heightAnchor.constraint(equalToConstant: 48),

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
            catStack.heightAnchor.constraint(equalToConstant: 66),

            tableView.topAnchor.constraint(equalTo: catStack.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    @objc private func queryChanged() {
        let q = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            showingCompletions = false
            displayedPlaces = PlacesStore.shared.recent
            tableView.reloadData()
        } else {
            showingCompletions = true
            completer.queryFragment = q
        }
    }

    @objc private func categoryTapped(_ sender: UIButton) {
        switch sender.tag {
        case 0:
            showingCompletions = false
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
        showingCompletions = true
        completer.queryFragment = query
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        resolveSearch(query: q)
        return true
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        completions = completer.results
        tableView.reloadData()
    }

    private func resolveSearch(query: String) {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let coord = userCoord {
            req.region = MKCoordinateRegion(center: coord, latitudinalMeters: 25000, longitudinalMeters: 25000)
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

    // MARK: - UITableViewDataSource / Delegate
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return showingCompletions ? completions.count : displayedPlaces.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SearchCell") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "SearchCell")
        cell.backgroundColor = AppTheme.sheetBg
        cell.contentView.backgroundColor = AppTheme.sheetBg
        cell.textLabel?.textColor = AppTheme.textPrimary
        cell.textLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        cell.detailTextLabel?.textColor = AppTheme.textSecondary
        cell.detailTextLabel?.font = .systemFont(ofSize: 13, weight: .regular)
        cell.imageView?.tintColor = AppTheme.accentCyan

        if showingCompletions {
            let item = completions[indexPath.row]
            cell.textLabel?.text = item.title
            cell.detailTextLabel?.text = item.subtitle
            cell.imageView?.image = UIImage(systemName: "mappin.and.ellipse")
        } else {
            let item = displayedPlaces[indexPath.row]
            cell.textLabel?.text = item.name
            cell.detailTextLabel?.text = item.address
            cell.imageView?.image = UIImage(systemName: "clock.arrow.circlepath")
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if showingCompletions {
            let comp = completions[indexPath.row]
            let req = MKLocalSearch.Request(completion: comp)
            MKLocalSearch(request: req).start { [weak self] resp, _ in
                guard let self = self, let item = resp?.mapItems.first else { return }
                let coord = item.placemark.coordinate
                let place = SavedPlaceItem(
                    id: UUID().uuidString,
                    name: item.name ?? comp.title,
                    address: item.placemark.title ?? comp.subtitle,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: "search"
                )
                self.dismiss(animated: true) {
                    self.onSelectPlace?(place)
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
