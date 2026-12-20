import UIKit
import MapKit
import CoreLocation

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
    private let savedKey = "lv130_saved_places"
    private let recentKey = "lv130_recent_places"
    private let homeKey = "lv130_home_place"
    private let workKey = "lv130_work_place"

    var saved: [SavedPlaceItem] {
        get { load(key: savedKey) }
        set { save(newValue, key: savedKey) }
    }

    var recent: [SavedPlaceItem] {
        get {
            let items = load(key: recentKey)
            if items.isEmpty {
                return [
                    SavedPlaceItem(id: "def1", name: "1272 Kha Vạn Cân", address: "1272 Đường Kha Vạn Cân, Thủ Đức, TP.HCM", latitude: 10.8586, longitude: 106.7574, category: "recent"),
                    SavedPlaceItem(id: "def2", name: "Co.opmart Xa Lộ Hà Nội", address: "191 Quang Trung, Hiệp Phú, Thủ Đức", latitude: 10.8489, longitude: 106.7749, category: "food"),
                    SavedPlaceItem(id: "def3", name: "Sân bay Tân Sơn Nhất", address: "Trường Sơn, Tân Bình, TP.HCM", latitude: 10.8185, longitude: 106.6588, category: "saved")
                ]
            }
            return items
        }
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

// MARK: - Map Alert Annotations (Cam phạt nguội, Đèn giao thông, Công trình, Thu hẹp làn)
enum RoadAlertKind: String {
    case speedCam = "Camera phạt nguội + đèn đỏ"
    case trafficLight = "Đèn tín hiệu giao thông"
    case roadwork = "Công trình rào chắn"
    case laneNarrow = "Thu hẹp làn đường"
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

// MARK: - Main Waze-Style Phone View Controller
final class PhoneViewController: UIViewController, MKMapViewDelegate, CLLocationManagerDelegate {

    private let mapView = MKMapView()
    private let locationManager = CLLocationManager()
    private var telemetryObserver: NSObjectProtocol?

    private var is3DMode = true
    private var isMuted = false
    private var showSpeedCams = true
    private var showTrafficLights = true
    private var sheetExpanded = false
    private var currentLimitKmh = 60
    private var activeDest: SavedPlaceItem?
    private var activeEtaText = "Sẵn sàng"
    private var hasSeededAlerts = false

    // Floating HUD elements
    private let menuBtn = UIButton(type: .system)
    private let muteBtn = UIButton(type: .system)
    private let tiltBtn = UIButton(type: .system)
    private let zoomInBtn = UIButton(type: .system)
    private let zoomOutBtn = UIButton(type: .system)
    private let recenterBtn = UIButton(type: .system)
    private let reportBtn = UIButton(type: .system)

    private let speedDialView = UIView()
    private let speedNumLabel = UILabel()
    private let speedUnitLabel = UILabel()
    private let limitRingLabel = UILabel()

    private let statusPill = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let etaLabel = UILabel()

    private let alertBanner = UIView()
    private let alertTitleLabel = UILabel()
    private let alertSubLabel = UILabel()

    // Bottom Sheet (Waze style)
    private let bottomSheet = UIView()
    private var sheetHeightConstraint: NSLayoutConstraint!
    private let sheetContentStack = UIStackView()
    private let recentListStack = UIStackView()
    private let routeBar = UIView()
    private let routeBarLabel = UILabel()

    // Slide-out Settings Drawer
    private let drawerBackdrop = UIView()
    private let drawerPanel = UIView()
    private let liveActivitySwitch = UISwitch()
    private let demoSwitch = UISwitch()
    private let camSwitch = UISwitch()
    private let lightSwitch = UISwitch()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 243/255, green: 245/255, blue: 248/255, alpha: 1)

        setupMap()
        setupFloatingControls()
        setupBottomSheet()
        setupDrawer()
        setupLocation()

        telemetryObserver = NotificationCenter.default.addObserver(
            forName: TelemetryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshTelemetry()
        }
        refreshTelemetry()
        refreshRecentRows()
    }

    deinit {
        if let obs = telemetryObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Map Setup (Moderate 3D Waze Camera + Smooth Pan/Zoom)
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
        mapView.overrideUserInterfaceStyle = .light

        let cfg = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
        cfg.showsTraffic = true
        mapView.preferredConfiguration = cfg

        view.addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.topAnchor.constraint(equalTo: view.topAnchor),
            mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // Initial camera centered on QL52 / Võ Nguyên Giáp (Thủ Đức) until live GPS locks
        let defaultCoord = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)
        let cam = MKMapCamera(lookingAtCenter: defaultCoord, fromDistance: 680, pitch: 48, heading: 18)
        mapView.setCamera(cam, animated: false)
        seedNearbyRoadAlerts(around: defaultCoord)
    }

    private func seedNearbyRoadAlerts(around center: CLLocationCoordinate2D) {
        let existing = mapView.annotations.compactMap { $0 as? RoadAlertAnnotation }
        mapView.removeAnnotations(existing)

        var list: [RoadAlertAnnotation] = []
        if showSpeedCams {
            list.append(RoadAlertAnnotation(
                coordinate: CLLocationCoordinate2D(latitude: center.latitude + 0.0018, longitude: center.longitude - 0.0005),
                kind: .speedCam,
                subtitle: "Camera phạt nguội + đèn đỏ · 240 m"
            ))
            list.append(RoadAlertAnnotation(
                coordinate: CLLocationCoordinate2D(latitude: center.latitude + 0.0024, longitude: center.longitude + 0.0009),
                kind: .speedCam,
                subtitle: "Camera giám sát tốc độ · 320 m"
            ))
        }
        if showTrafficLights {
            list.append(RoadAlertAnnotation(
                coordinate: CLLocationCoordinate2D(latitude: center.latitude + 0.0036, longitude: center.longitude + 0.0002),
                kind: .trafficLight,
                subtitle: "Đèn tín hiệu giao lộ phía trước"
            ))
        }
        list.append(RoadAlertAnnotation(
            coordinate: CLLocationCoordinate2D(latitude: center.latitude + 0.0012, longitude: center.longitude + 0.0021),
            kind: .roadwork,
            subtitle: "Rào chắn thi công · Chú ý giảm tốc"
        ))
        list.append(RoadAlertAnnotation(
            coordinate: CLLocationCoordinate2D(latitude: center.latitude - 0.0014, longitude: center.longitude - 0.0008),
            kind: .laneNarrow,
            subtitle: "Cảnh báo thu hẹp làn đường · 140 m"
        ))
        mapView.addAnnotations(list)
        hasSeededAlerts = true
    }

    private func setupLocation() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        if !hasSeededAlerts || activeDest == nil {
            if !hasSeededAlerts {
                seedNearbyRoadAlerts(around: loc.coordinate)
            }
        }
    }

    // MARK: - Floating Waze Controls
    private func styleFloatingButton(_ btn: UIButton, round: Bool, bg: UIColor = .white, fg: UIColor = .label) {
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.backgroundColor = bg
        btn.tintColor = fg
        btn.setTitleColor(fg, for: .normal)
        btn.layer.cornerRadius = round ? 22 : 14
        btn.layer.shadowColor = UIColor.black.cgColor
        btn.layer.shadowOpacity = 0.16
        btn.layer.shadowOffset = CGSize(width: 0, height: 3)
        btn.layer.shadowRadius = 8
    }

    private func setupFloatingControls() {
        // Top-left Menu button
        styleFloatingButton(menuBtn, round: false)
        menuBtn.setImage(UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        menuBtn.addTarget(self, action: #selector(openDrawer), for: .touchUpInside)
        view.addSubview(menuBtn)

        // Top-right stack: Sound, 3D/2D, +, -
        styleFloatingButton(muteBtn, round: true)
        muteBtn.setImage(UIImage(systemName: "speaker.wave.2.fill"), for: .normal)
        muteBtn.addTarget(self, action: #selector(toggleMute), for: .touchUpInside)

        styleFloatingButton(tiltBtn, round: true)
        tiltBtn.setTitle("3D", for: .normal)
        tiltBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        tiltBtn.addTarget(self, action: #selector(toggleTilt3D), for: .touchUpInside)

        styleFloatingButton(zoomInBtn, round: true)
        zoomInBtn.setTitle("+", for: .normal)
        zoomInBtn.titleLabel?.font = .systemFont(ofSize: 20, weight: .semibold)
        zoomInBtn.addTarget(self, action: #selector(zoomIn), for: .touchUpInside)

        styleFloatingButton(zoomOutBtn, round: true)
        zoomOutBtn.setTitle("−", for: .normal)
        zoomOutBtn.titleLabel?.font = .systemFont(ofSize: 20, weight: .semibold)
        zoomOutBtn.addTarget(self, action: #selector(zoomOut), for: .touchUpInside)

        let rightStack = UIStackView(arrangedSubviews: [muteBtn, tiltBtn, zoomInBtn, zoomOutBtn])
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.axis = .vertical
        rightStack.spacing = 8
        view.addSubview(rightStack)

        // Recenter button (dark gray circle with white arrow)
        styleFloatingButton(recenterBtn, round: true, bg: UIColor(white: 0.34, alpha: 0.94), fg: .white)
        recenterBtn.setImage(UIImage(systemName: "location.north.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)), for: .normal)
        recenterBtn.addTarget(self, action: #selector(recenterCamera), for: .touchUpInside)
        view.addSubview(recenterBtn)

        // Speedometer dark circle + overlapping red speed-limit ring
        speedDialView.translatesAutoresizingMaskIntoConstraints = false
        speedDialView.backgroundColor = UIColor(red: 34/255, green: 38/255, blue: 46/255, alpha: 0.96)
        speedDialView.layer.cornerRadius = 33
        speedDialView.layer.borderWidth = 2.5
        speedDialView.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        speedDialView.layer.shadowColor = UIColor.black.cgColor
        speedDialView.layer.shadowOpacity = 0.25
        speedDialView.layer.shadowOffset = CGSize(width: 0, height: 4)
        speedDialView.layer.shadowRadius = 10

        speedNumLabel.translatesAutoresizingMaskIntoConstraints = false
        speedNumLabel.font = .monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        speedNumLabel.textColor = .white
        speedNumLabel.textAlignment = .center
        speedNumLabel.text = "0"

        speedUnitLabel.translatesAutoresizingMaskIntoConstraints = false
        speedUnitLabel.font = .systemFont(ofSize: 11, weight: .medium)
        speedUnitLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        speedUnitLabel.textAlignment = .center
        speedUnitLabel.text = "km/h"

        speedDialView.addSubview(speedNumLabel)
        speedDialView.addSubview(speedUnitLabel)
        view.addSubview(speedDialView)

        limitRingLabel.translatesAutoresizingMaskIntoConstraints = false
        limitRingLabel.backgroundColor = .white
        limitRingLabel.textColor = .black
        limitRingLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        limitRingLabel.textAlignment = .center
        limitRingLabel.text = "\(currentLimitKmh)"
        limitRingLabel.layer.cornerRadius = 16
        limitRingLabel.layer.masksToBounds = true
        limitRingLabel.layer.borderWidth = 3.2
        limitRingLabel.layer.borderColor = UIColor.systemRed.cgColor
        view.addSubview(limitRingLabel)

        // Yellow Alert/Report square button (bottom-right)
        styleFloatingButton(reportBtn, round: false, bg: UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1), fg: .black)
        reportBtn.layer.cornerRadius = 16
        reportBtn.setImage(UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .bold)), for: .normal)
        reportBtn.addTarget(self, action: #selector(triggerQuickReport), for: .touchUpInside)
        view.addSubview(reportBtn)

        // Floating Safe Distance pill above bottom sheet
        statusPill.translatesAutoresizingMaskIntoConstraints = false
        statusPill.backgroundColor = .white
        statusPill.layer.cornerRadius = 22
        statusPill.layer.shadowColor = UIColor.black.cgColor
        statusPill.layer.shadowOpacity = 0.14
        statusPill.layer.shadowOffset = CGSize(width: 0, height: 3)
        statusPill.layer.shadowRadius = 10

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = .systemGreen
        statusDot.layer.cornerRadius = 5

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.textColor = .black

        etaLabel.translatesAutoresizingMaskIntoConstraints = false
        etaLabel.font = .systemFont(ofSize: 13, weight: .medium)
        etaLabel.textColor = .secondaryLabel
        etaLabel.text = activeEtaText

        statusPill.addSubview(statusDot)
        statusPill.addSubview(statusLabel)
        statusPill.addSubview(etaLabel)
        view.addSubview(statusPill)

        // Top Alert Banner (hidden by default)
        alertBanner.translatesAutoresizingMaskIntoConstraints = false
        alertBanner.backgroundColor = .white
        alertBanner.layer.cornerRadius = 14
        alertBanner.layer.shadowColor = UIColor.black.cgColor
        alertBanner.layer.shadowOpacity = 0.16
        alertBanner.layer.shadowOffset = CGSize(width: 0, height: 4)
        alertBanner.layer.shadowRadius = 10
        alertBanner.isHidden = true

        alertTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        alertTitleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        alertTitleLabel.textColor = .black
        alertSubLabel.translatesAutoresizingMaskIntoConstraints = false
        alertSubLabel.font = .systemFont(ofSize: 12, weight: .regular)
        alertSubLabel.textColor = .secondaryLabel

        let alertStack = UIStackView(arrangedSubviews: [alertTitleLabel, alertSubLabel])
        alertStack.translatesAutoresizingMaskIntoConstraints = false
        alertStack.axis = .vertical
        alertStack.spacing = 2
        alertBanner.addSubview(alertStack)
        view.addSubview(alertBanner)

        NSLayoutConstraint.activate([
            menuBtn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            menuBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            menuBtn.widthAnchor.constraint(equalToConstant: 46),
            menuBtn.heightAnchor.constraint(equalToConstant: 46),

            rightStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            rightStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            muteBtn.widthAnchor.constraint(equalToConstant: 44), muteBtn.heightAnchor.constraint(equalToConstant: 44),
            tiltBtn.widthAnchor.constraint(equalToConstant: 44), tiltBtn.heightAnchor.constraint(equalToConstant: 44),
            zoomInBtn.widthAnchor.constraint(equalToConstant: 44), zoomInBtn.heightAnchor.constraint(equalToConstant: 44),
            zoomOutBtn.widthAnchor.constraint(equalToConstant: 44), zoomOutBtn.heightAnchor.constraint(equalToConstant: 44),

            alertBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            alertBanner.leadingAnchor.constraint(equalTo: menuBtn.trailingAnchor, constant: 10),
            alertBanner.trailingAnchor.constraint(equalTo: rightStack.leadingAnchor, constant: -10),
            alertStack.topAnchor.constraint(equalTo: alertBanner.topAnchor, constant: 8),
            alertStack.bottomAnchor.constraint(equalTo: alertBanner.bottomAnchor, constant: -8),
            alertStack.leadingAnchor.constraint(equalTo: alertBanner.leadingAnchor, constant: 12),
            alertStack.trailingAnchor.constraint(equalTo: alertBanner.trailingAnchor, constant: -12),

            speedDialView.widthAnchor.constraint(equalToConstant: 66),
            speedDialView.heightAnchor.constraint(equalToConstant: 66),
            speedNumLabel.centerXAnchor.constraint(equalTo: speedDialView.centerXAnchor),
            speedNumLabel.topAnchor.constraint(equalTo: speedDialView.topAnchor, constant: 12),
            speedUnitLabel.centerXAnchor.constraint(equalTo: speedDialView.centerXAnchor),
            speedUnitLabel.topAnchor.constraint(equalTo: speedNumLabel.bottomAnchor, constant: -2),

            limitRingLabel.widthAnchor.constraint(equalToConstant: 32),
            limitRingLabel.heightAnchor.constraint(equalToConstant: 32),
            limitRingLabel.topAnchor.constraint(equalTo: speedDialView.topAnchor, constant: -4),
            limitRingLabel.trailingAnchor.constraint(equalTo: speedDialView.trailingAnchor, constant: 8),

            recenterBtn.widthAnchor.constraint(equalToConstant: 44),
            recenterBtn.heightAnchor.constraint(equalToConstant: 44),
            recenterBtn.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            recenterBtn.bottomAnchor.constraint(equalTo: speedDialView.topAnchor, constant: -10),

            reportBtn.widthAnchor.constraint(equalToConstant: 52),
            reportBtn.heightAnchor.constraint(equalToConstant: 52),
            reportBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            statusPill.heightAnchor.constraint(equalToConstant: 44),
            statusPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            statusPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            statusDot.widthAnchor.constraint(equalToConstant: 10),
            statusDot.heightAnchor.constraint(equalToConstant: 10),
            statusDot.leadingAnchor.constraint(equalTo: statusPill.leadingAnchor, constant: 16),
            statusDot.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor),
            etaLabel.trailingAnchor.constraint(equalTo: statusPill.trailingAnchor, constant: -16),
            etaLabel.centerYAnchor.constraint(equalTo: statusPill.centerYAnchor)
        ])
    }

    // MARK: - Waze Bottom Sheet
    private func setupBottomSheet() {
        bottomSheet.translatesAutoresizingMaskIntoConstraints = false
        bottomSheet.backgroundColor = .white
        bottomSheet.layer.cornerRadius = 24
        bottomSheet.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bottomSheet.layer.shadowColor = UIColor.black.cgColor
        bottomSheet.layer.shadowOpacity = 0.14
        bottomSheet.layer.shadowOffset = CGSize(width: 0, height: -4)
        bottomSheet.layer.shadowRadius = 14
        view.addSubview(bottomSheet)

        sheetHeightConstraint = bottomSheet.heightAnchor.constraint(equalToConstant: 132)
        NSLayoutConstraint.activate([
            bottomSheet.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomSheet.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomSheet.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sheetHeightConstraint,

            statusPill.bottomAnchor.constraint(equalTo: bottomSheet.topAnchor, constant: -12),
            speedDialView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            speedDialView.bottomAnchor.constraint(equalTo: statusPill.topAnchor, constant: -10),
            reportBtn.bottomAnchor.constraint(equalTo: statusPill.topAnchor, constant: -10)
        ])

        // Drag handle
        let handle = UIView()
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.backgroundColor = UIColor.systemGray3
        handle.layer.cornerRadius = 2.5
        let handleBtn = UIButton(type: .custom)
        handleBtn.translatesAutoresizingMaskIntoConstraints = false
        handleBtn.addTarget(self, action: #selector(toggleBottomSheet), for: .touchUpInside)
        handleBtn.addSubview(handle)
        bottomSheet.addSubview(handleBtn)

        // Search pill ("Bạn muốn đi đâu?")
        let searchPill = UIButton(type: .system)
        searchPill.translatesAutoresizingMaskIntoConstraints = false
        searchPill.backgroundColor = UIColor(red: 241/255, green: 243/255, blue: 246/255, alpha: 1)
        searchPill.layer.cornerRadius = 24
        searchPill.contentHorizontalAlignment = .leading
        searchPill.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        searchPill.setTitle("  Bạn muốn đi đâu?", for: .normal)
        searchPill.tintColor = .secondaryLabel
        searchPill.setTitleColor(.secondaryLabel, for: .normal)
        searchPill.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        searchPill.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        searchPill.addTarget(self, action: #selector(openFullSearch), for: .touchUpInside)
        bottomSheet.addSubview(searchPill)

        // Active Route quick handoff bar (shown when a route is selected)
        routeBar.translatesAutoresizingMaskIntoConstraints = false
        routeBar.backgroundColor = UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 1)
        routeBar.layer.cornerRadius = 14
        routeBar.isHidden = true

        routeBarLabel.translatesAutoresizingMaskIntoConstraints = false
        routeBarLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        routeBarLabel.textColor = .black

        let wazeGoBtn = UIButton(type: .system)
        wazeGoBtn.translatesAutoresizingMaskIntoConstraints = false
        wazeGoBtn.setTitle("Waze", for: .normal)
        wazeGoBtn.backgroundColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1)
        wazeGoBtn.setTitleColor(.white, for: .normal)
        wazeGoBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        wazeGoBtn.layer.cornerRadius = 10
        wazeGoBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        wazeGoBtn.addTarget(self, action: #selector(openActiveInWaze), for: .touchUpInside)

        let appleGoBtn = UIButton(type: .system)
        appleGoBtn.translatesAutoresizingMaskIntoConstraints = false
        appleGoBtn.setTitle("Maps", for: .normal)
        appleGoBtn.backgroundColor = .white
        appleGoBtn.setTitleColor(.black, for: .normal)
        appleGoBtn.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        appleGoBtn.layer.cornerRadius = 10
        appleGoBtn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        appleGoBtn.addTarget(self, action: #selector(openActiveInAppleMaps), for: .touchUpInside)

        routeBar.addSubview(routeBarLabel)
        routeBar.addSubview(wazeGoBtn)
        routeBar.addSubview(appleGoBtn)

        // 3 Quick Cards: Nhà, Cơ quan, + Mới
        let homeBtn = makeQuickCard(title: "Nhà", systemIcon: "house.fill", tint: .systemOrange, action: #selector(tapHomeShortcut))
        let workBtn = makeQuickCard(title: "Cơ quan", systemIcon: "briefcase.fill", tint: .systemBrown, action: #selector(tapWorkShortcut))
        let newBtn = makeQuickCard(title: "Mới", systemIcon: "plus", tint: .systemBlue, action: #selector(openFullSearch))

        let quickRow = UIStackView(arrangedSubviews: [homeBtn, workBtn, newBtn])
        quickRow.axis = .horizontal
        quickRow.distribution = .fillEqually
        quickRow.spacing = 10

        let recentHeader = UILabel()
        recentHeader.text = "Gần đây"
        recentHeader.font = .systemFont(ofSize: 13, weight: .medium)
        recentHeader.textColor = .secondaryLabel

        recentListStack.axis = .vertical
        recentListStack.spacing = 8

        sheetContentStack.translatesAutoresizingMaskIntoConstraints = false
        sheetContentStack.axis = .vertical
        sheetContentStack.spacing = 12
        sheetContentStack.addArrangedSubview(routeBar)
        sheetContentStack.addArrangedSubview(quickRow)
        sheetContentStack.addArrangedSubview(recentHeader)
        sheetContentStack.addArrangedSubview(recentListStack)
        bottomSheet.addSubview(sheetContentStack)

        NSLayoutConstraint.activate([
            handleBtn.topAnchor.constraint(equalTo: bottomSheet.topAnchor, constant: 4),
            handleBtn.centerXAnchor.constraint(equalTo: bottomSheet.centerXAnchor),
            handleBtn.widthAnchor.constraint(equalToConstant: 120),
            handleBtn.heightAnchor.constraint(equalToConstant: 20),
            handle.centerXAnchor.constraint(equalTo: handleBtn.centerXAnchor),
            handle.centerYAnchor.constraint(equalTo: handleBtn.centerYAnchor),
            handle.widthAnchor.constraint(equalToConstant: 42),
            handle.heightAnchor.constraint(equalToConstant: 5),

            searchPill.topAnchor.constraint(equalTo: handleBtn.bottomAnchor, constant: 6),
            searchPill.leadingAnchor.constraint(equalTo: bottomSheet.leadingAnchor, constant: 16),
            searchPill.trailingAnchor.constraint(equalTo: bottomSheet.trailingAnchor, constant: -16),
            searchPill.heightAnchor.constraint(equalToConstant: 48),

            routeBar.heightAnchor.constraint(equalToConstant: 44),
            routeBarLabel.leadingAnchor.constraint(equalTo: routeBar.leadingAnchor, constant: 12),
            routeBarLabel.centerYAnchor.constraint(equalTo: routeBar.centerYAnchor),
            appleGoBtn.trailingAnchor.constraint(equalTo: routeBar.trailingAnchor, constant: -8),
            appleGoBtn.centerYAnchor.constraint(equalTo: routeBar.centerYAnchor),
            wazeGoBtn.trailingAnchor.constraint(equalTo: appleGoBtn.leadingAnchor, constant: -6),
            wazeGoBtn.centerYAnchor.constraint(equalTo: routeBar.centerYAnchor),
            routeBarLabel.trailingAnchor.constraint(lessThanOrEqualTo: wazeGoBtn.leadingAnchor, constant: -8),

            sheetContentStack.topAnchor.constraint(equalTo: searchPill.bottomAnchor, constant: 12),
            sheetContentStack.leadingAnchor.constraint(equalTo: bottomSheet.leadingAnchor, constant: 16),
            sheetContentStack.trailingAnchor.constraint(equalTo: bottomSheet.trailingAnchor, constant: -16)
        ])

        // Swipe gestures on bottom sheet
        let swipeUp = UISwipeGestureRecognizer(target: self, action: #selector(expandSheet))
        swipeUp.direction = .up
        bottomSheet.addGestureRecognizer(swipeUp)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(collapseSheet))
        swipeDown.direction = .down
        bottomSheet.addGestureRecognizer(swipeDown)
    }

    private func makeQuickCard(title: String, systemIcon: String, tint: UIColor, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.backgroundColor = .white
        btn.layer.cornerRadius = 14
        btn.layer.borderWidth = 1
        btn.layer.borderColor = UIColor.systemGray5.cgColor
        btn.setImage(UIImage(systemName: systemIcon), for: .normal)
        btn.setTitle(" \(title)", for: .normal)
        btn.tintColor = tint
        btn.setTitleColor(.black, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        btn.heightAnchor.constraint(equalToConstant: 48).isActive = true
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    private func refreshRecentRows() {
        recentListStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in PlacesStore.shared.recent.prefix(2) {
            let row = UIButton(type: .system)
            row.backgroundColor = UIColor(red: 247/255, green: 248/255, blue: 250/255, alpha: 1)
            row.layer.cornerRadius = 12
            row.contentHorizontalAlignment = .leading
            row.contentEdgeInsets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            row.setImage(UIImage(systemName: "clock.arrow.circlepath"), for: .normal)
            row.tintColor = .label
            row.setTitle("  \(item.name)", for: .normal)
            row.setTitleColor(.black, for: .normal)
            row.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
            row.addAction(UIAction { [weak self] _ in
                self?.routeTo(item: item)
            }, for: .touchUpInside)
            recentListStack.addArrangedSubview(row)
        }
    }

    // MARK: - Slide-out Settings Drawer
    private func setupDrawer() {
        drawerBackdrop.translatesAutoresizingMaskIntoConstraints = false
        drawerBackdrop.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        drawerBackdrop.alpha = 0
        drawerBackdrop.isHidden = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(closeDrawer))
        drawerBackdrop.addGestureRecognizer(tap)
        view.addSubview(drawerBackdrop)

        drawerPanel.translatesAutoresizingMaskIntoConstraints = false
        drawerPanel.backgroundColor = .white
        drawerPanel.layer.cornerRadius = 22
        drawerPanel.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        drawerPanel.isHidden = true
        view.addSubview(drawerPanel)

        let title = UILabel()
        title.text = "Cài đặt LaneView v1.3.0"
        title.font = .systemFont(ofSize: 18, weight: .bold)
        title.textColor = .black

        liveActivitySwitch.isOn = TelemetryStore.shared.snapshot.liveActivityRunning
        liveActivitySwitch.addTarget(self, action: #selector(toggleLiveActivity), for: .valueChanged)

        demoSwitch.isOn = TelemetryStore.shared.snapshot.demoMode
        demoSwitch.addTarget(self, action: #selector(toggleDemoMode), for: .valueChanged)

        camSwitch.isOn = showSpeedCams
        camSwitch.addTarget(self, action: #selector(toggleCamLayer), for: .valueChanged)

        lightSwitch.isOn = showTrafficLights
        lightSwitch.addTarget(self, action: #selector(toggleLightLayer), for: .valueChanged)

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("Đóng", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        closeBtn.addTarget(self, action: #selector(closeDrawer), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            title,
            makeSwitchRow("Dynamic Island", sw: liveActivitySwitch),
            makeSwitchRow("Camera phạt nguội", sw: camSwitch),
            makeSwitchRow("Đèn tín hiệu giao thông", sw: lightSwitch),
            makeSwitchRow("Chế độ mô phỏng (64 km/h)", sw: demoSwitch),
            closeBtn
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        drawerPanel.addSubview(stack)

        NSLayoutConstraint.activate([
            drawerBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            drawerBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            drawerBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drawerBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            drawerPanel.topAnchor.constraint(equalTo: view.topAnchor),
            drawerPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            drawerPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drawerPanel.widthAnchor.constraint(equalToConstant: 290),

            stack.topAnchor.constraint(equalTo: drawerPanel.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: drawerPanel.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: drawerPanel.trailingAnchor, constant: -18)
        ])
    }

    private func makeSwitchRow(_ title: String, sw: UISwitch) -> UIView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = .systemFont(ofSize: 15, weight: .medium)
        lbl.textColor = .black
        let row = UIStackView(arrangedSubviews: [lbl, sw])
        row.axis = .horizontal
        row.alignment = .center
        return row
    }

    // MARK: - Actions & Routing
    private func refreshTelemetry() {
        let snap = TelemetryStore.shared.snapshot
        let spd = snap.demoMode ? 64 : (snap.speedKmh ?? 0)
        let minSafe = SafeDistanceCalc.minSafeDistanceM(for: spd) ?? 10
        let over = spd > currentLimitKmh

        speedNumLabel.text = "\(spd)"
        speedNumLabel.textColor = over ? .systemRed : .white
        speedDialView.layer.borderColor = (over ? UIColor.systemRed : UIColor.white.withAlphaComponent(0.2)).cgColor
        statusDot.backgroundColor = over ? .systemRed : .systemGreen
        statusLabel.text = "Khoảng cách tối thiểu \(minSafe) m"
        etaLabel.text = activeEtaText

        liveActivitySwitch.isOn = snap.liveActivityRunning
        demoSwitch.isOn = snap.demoMode
    }

    @objc private func toggleBottomSheet() {
        if sheetExpanded { collapseSheet() } else { expandSheet() }
    }

    @objc private func expandSheet() {
        sheetExpanded = true
        sheetHeightConstraint.constant = activeDest != nil ? 350 : 300
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.5, options: [], animations: {
            self.view.layoutIfNeeded()
        }, completion: nil)
    }

    @objc private func collapseSheet() {
        sheetExpanded = false
        sheetHeightConstraint.constant = activeDest != nil ? 186 : 132
        UIView.animate(withDuration: 0.25) {
            self.view.layoutIfNeeded()
        }
    }

    @objc private func openFullSearch() {
        let vc = WazeSearchViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.onSelectPlace = { [weak self] place in
            self?.routeTo(item: place)
        }
        present(vc, animated: true)
    }

    @objc private func tapHomeShortcut() {
        if let h = PlacesStore.shared.home {
            routeTo(item: h)
        } else {
            let defHome = SavedPlaceItem(id: "home", name: "Nhà", address: "62 Đường Số 5, TP. Hồ Chí Minh", latitude: 10.8520, longitude: 106.7625, category: "home")
            PlacesStore.shared.home = defHome
            routeTo(item: defHome)
        }
    }

    @objc private func tapWorkShortcut() {
        if let w = PlacesStore.shared.work {
            routeTo(item: w)
        } else {
            openFullSearch()
        }
    }

    func routeTo(item: SavedPlaceItem) {
        activeDest = item
        PlacesStore.shared.addRecent(item)
        refreshRecentRows()

        let destCoord = CLLocationCoordinate2D(latitude: item.latitude, longitude: item.longitude)
        let originCoord = mapView.userLocation.location?.coordinate ?? CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)

        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: originCoord))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destCoord))
        req.transportType = .automobile

        routeBar.isHidden = false
        routeBarLabel.text = "Đang tìm đường tới \(item.name)..."
        collapseSheet()

        MKDirections(request: req).calculate { [weak self] resp, _ in
            guard let self = self else { return }
            self.mapView.removeOverlays(self.mapView.overlays)
            if let route = resp?.routes.first {
                self.mapView.addOverlay(route.polyline)
                let mins = max(1, Int(round(route.expectedTravelTime / 60.0)))
                let km = String(format: "%.1f km", route.distance / 1000.0)
                self.activeEtaText = "\(mins) phút"
                self.routeBarLabel.text = "\(item.name) · \(km) (\(mins) phút)"
                self.etaLabel.text = self.activeEtaText
                let rect = route.polyline.boundingMapRect
                self.mapView.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 90, left: 40, bottom: 240, right: 40), animated: true)
            } else {
                self.routeBarLabel.text = item.name
                let cam = MKMapCamera(lookingAtCenter: destCoord, fromDistance: 720, pitch: self.is3DMode ? 48 : 0, heading: 0)
                self.mapView.setCamera(cam, animated: true)
            }
        }
    }

    @objc private func openActiveInWaze() {
        guard let dest = activeDest else { return }
        let urlStr = "waze://?ll=\(dest.latitude),\(dest.longitude)&navigate=yes"
        if let url = URL(string: urlStr), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        } else {
            openActiveInAppleMaps()
        }
    }

    @objc private func openActiveInAppleMaps() {
        guard let dest = activeDest else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: dest.latitude, longitude: dest.longitude)))
        item.name = dest.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    @objc private func toggleMute() {
        isMuted.toggle()
        muteBtn.setImage(UIImage(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
    }

    @objc private func toggleTilt3D() {
        is3DMode.toggle()
        tiltBtn.setTitle(is3DMode ? "3D" : "2D", for: .normal)
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.pitch = is3DMode ? 48 : 0
        mapView.setCamera(cam, animated: true)
    }

    @objc private func zoomIn() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = max(180, cam.centerCoordinateDistance * 0.68)
        mapView.setCamera(cam, animated: true)
    }

    @objc private func zoomOut() {
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(25000, cam.centerCoordinateDistance * 1.45)
        mapView.setCamera(cam, animated: true)
    }

    @objc private func recenterCamera() {
        let center = mapView.userLocation.location?.coordinate ?? CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)
        let heading: CLLocationDirection = max(0, mapView.userLocation.location?.course ?? 0)
        let cam = MKMapCamera(lookingAtCenter: center, fromDistance: 650, pitch: is3DMode ? 48 : 0, heading: heading)
        mapView.setCamera(cam, animated: true)
    }

    @objc private func triggerQuickReport() {
        showAlertBanner(title: "Báo cáo nhanh giao thông", subtitle: "Đã đánh dấu cảnh báo tại vị trí hiện tại")
    }

    private func showAlertBanner(title: String, subtitle: String) {
        alertTitleLabel.text = title
        alertSubLabel.text = subtitle
        alertBanner.isHidden = false
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideAlertBanner), object: nil)
        perform(#selector(hideAlertBanner), with: nil, afterDelay: 3.2)
    }

    @objc private func hideAlertBanner() {
        alertBanner.isHidden = true
    }

    @objc private func openDrawer() {
        drawerBackdrop.isHidden = false
        drawerPanel.isHidden = false
        UIView.animate(withDuration: 0.22) {
            self.drawerBackdrop.alpha = 1
        }
    }

    @objc private func closeDrawer() {
        UIView.animate(withDuration: 0.2, animations: {
            self.drawerBackdrop.alpha = 0
        }) { _ in
            self.drawerBackdrop.isHidden = true
            self.drawerPanel.isHidden = true
        }
    }

    @objc private func toggleLiveActivity() { TelemetryStore.shared.toggleLiveActivity() }
    @objc private func toggleDemoMode() { TelemetryStore.shared.toggleDemo() }
    @objc private func toggleCamLayer() {
        showSpeedCams = camSwitch.isOn
        seedNearbyRoadAlerts(around: mapView.centerCoordinate)
    }
    @objc private func toggleLightLayer() {
        showTrafficLights = lightSwitch.isOn
        seedNearbyRoadAlerts(around: mapView.centerCoordinate)
    }

    // MARK: - MKMapViewDelegate (Polyline + Custom Waze Alert Icons)
    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let poly = overlay as? MKPolyline {
            let r = MKPolylineRenderer(polyline: poly)
            r.strokeColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 0.95)
            r.lineWidth = 7
            r.lineCap = .round
            return r
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        guard let alert = annotation as? RoadAlertAnnotation else { return nil }
        let id = "RoadAlertPin"
        let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) ?? MKAnnotationView(annotation: alert, reuseIdentifier: id)
        view.annotation = alert
        view.canShowCallout = false
        view.image = renderAlertMarkerImage(kind: alert.kind)
        return view
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        if let alert = view.annotation as? RoadAlertAnnotation {
            showAlertBanner(title: alert.kind.rawValue, subtitle: alert.subtitle ?? "")
            mapView.deselectAnnotation(alert, animated: true)
        }
    }

    private func renderAlertMarkerImage(kind: RoadAlertKind) -> UIImage {
        let size = CGSize(width: 34, height: 34)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
            switch kind {
            case .speedCam:
                UIColor.systemTeal.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 8).fill()
                UIColor.white.setStroke()
                let p = UIBezierPath(ovalIn: rect.insetBy(dx: 7, dy: 7))
                p.lineWidth = 2.5
                p.stroke()
            case .trafficLight:
                UIColor.darkGray.setFill()
                UIBezierPath(roundedRect: CGRect(x: 10, y: 2, width: 14, height: 30), cornerRadius: 5).fill()
                UIColor.systemRed.setFill(); UIBezierPath(ovalIn: CGRect(x: 14, y: 5, width: 6, height: 6)).fill()
                UIColor.systemYellow.setFill(); UIBezierPath(ovalIn: CGRect(x: 14, y: 14, width: 6, height: 6)).fill()
                UIColor.systemGreen.setFill(); UIBezierPath(ovalIn: CGRect(x: 14, y: 23, width: 6, height: 6)).fill()
            case .roadwork:
                UIColor.systemOrange.setFill()
                UIBezierPath(ovalIn: rect).fill()
                UIColor.white.setFill()
                UIBezierPath(roundedRect: CGRect(x: 9, y: 13, width: 16, height: 6), cornerRadius: 2).fill()
            case .laneNarrow:
                UIColor.systemYellow.setFill()
                let d = UIBezierPath()
                d.move(to: CGPoint(x: 17, y: 3))
                d.addLine(to: CGPoint(x: 31, y: 17))
                d.addLine(to: CGPoint(x: 17, y: 31))
                d.addLine(to: CGPoint(x: 3, y: 17))
                d.close()
                d.fill()
                UIColor.black.setStroke()
                d.lineWidth = 2
                d.stroke()
            }
        }
    }
}

// MARK: - Full-Screen Waze Search View Controller (Matches Screenshot 2)
final class WazeSearchViewController: UIViewController, UITextFieldDelegate, MKLocalSearchCompleterDelegate, UITableViewDataSource, UITableViewDelegate {

    var onSelectPlace: ((SavedPlaceItem) -> Void)?

    private let searchField = UITextField()
    private let completer = MKLocalSearchCompleter()
    private var completions: [MKLocalSearchCompletion] = []
    private var showingSavedOnly = false
    private let tableView = UITableView(frame: .zero, style: .plain)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white
        completer.delegate = self
        setupUI()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
    }

    private func setupUI() {
        // Top pill: < Back + Search input
        let pill = UIView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.backgroundColor = UIColor(red: 241/255, green: 243/255, blue: 246/255, alpha: 1)
        pill.layer.cornerRadius = 24
        view.addSubview(pill)

        let backBtn = UIButton(type: .system)
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        backBtn.tintColor = .label
        backBtn.addTarget(self, action: #selector(closeSelf), for: .touchUpInside)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholder = "Bạn muốn đi đâu?"
        searchField.font = .systemFont(ofSize: 16)
        searchField.returnKeyType = .search
        searchField.clearButtonMode = .whileEditing
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(textChanged), for: .editingChanged)

        pill.addSubview(backBtn)
        pill.addSubview(searchField)

        // 4 Category tiles: Đã lưu, Xăng, Đồ ăn, Bãi đỗ xe
        let catStack = UIStackView(arrangedSubviews: [
            makeCatTile("Đã lưu", icon: "bookmark.fill", color: .systemOrange) { [weak self] in
                self?.showingSavedOnly.toggle()
                self?.tableView.reloadData()
            },
            makeCatTile("Xăng", icon: "fuelpump.fill", color: .systemGreen) { [weak self] in
                self?.quickQuery("Trạm xăng")
            },
            makeCatTile("Đồ ăn", icon: "fork.knife", color: .systemTeal) { [weak self] in
                self?.quickQuery("Quán ăn")
            },
            makeCatTile("Bãi đỗ xe", icon: "parkingsign.circle.fill", color: .systemBlue) { [weak self] in
                self?.quickQuery("Bãi đỗ xe")
            }
        ])
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catStack.axis = .horizontal
        catStack.distribution = .fillEqually
        catStack.spacing = 10
        view.addSubview(catStack)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            pill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            pill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            pill.heightAnchor.constraint(equalToConstant: 48),

            backBtn.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            backBtn.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            backBtn.widthAnchor.constraint(equalToConstant: 36),
            backBtn.heightAnchor.constraint(equalToConstant: 36),

            searchField.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 6),
            searchField.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
            searchField.centerYAnchor.constraint(equalTo: pill.centerYAnchor),

            catStack.topAnchor.constraint(equalTo: pill.bottomAnchor, constant: 14),
            catStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            catStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            catStack.heightAnchor.constraint(equalToConstant: 74),

            tableView.topAnchor.constraint(equalTo: catStack.bottomAnchor, constant: 12),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func makeCatTile(_ title: String, icon: String, color: UIColor, tap: @escaping () -> Void) -> UIButton {
        var cfg = UIButton.Configuration.filled()
        cfg.baseBackgroundColor = UIColor(red: 244/255, green: 246/255, blue: 249/255, alpha: 1)
        cfg.baseForegroundColor = .black
        cfg.image = UIImage(systemName: icon)?.withTintColor(color, renderingMode: .alwaysOriginal)
        cfg.imagePlacement = .top
        cfg.imagePadding = 6
        cfg.title = title
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { inc in
            var out = inc
            out.font = .systemFont(ofSize: 12, weight: .semibold)
            return out
        }
        cfg.cornerStyle = .medium
        let btn = UIButton(configuration: cfg)
        btn.addAction(UIAction { _ in tap() }, for: .touchUpInside)
        return btn
    }

    private func quickQuery(_ q: String) {
        showingSavedOnly = false
        searchField.text = q
        completer.queryFragment = q
    }

    @objc private func closeSelf() { dismiss(animated: true) }

    @objc private func textChanged() {
        showingSavedOnly = false
        let q = searchField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if q.isEmpty {
            completions = []
            tableView.reloadData()
        } else {
            completer.queryFragment = q
        }
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        completions = completer.results
        tableView.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if !completions.isEmpty { return completions.count }
        if showingSavedOnly { return PlacesStore.shared.saved.count }
        return PlacesStore.shared.recent.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "PlaceCell")
        if !completions.isEmpty {
            let c = completions[indexPath.row]
            cell.textLabel?.text = c.title
            cell.detailTextLabel?.text = c.subtitle
            cell.imageView?.image = UIImage(systemName: "mappin.and.ellipse")
        } else {
            let list = showingSavedOnly ? PlacesStore.shared.saved : PlacesStore.shared.recent
            let item = list[indexPath.row]
            cell.textLabel?.text = item.name
            cell.detailTextLabel?.text = item.address
            cell.imageView?.image = UIImage(systemName: showingSavedOnly ? "bookmark.fill" : "clock.arrow.circlepath")
        }
        cell.textLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if !completions.isEmpty {
            let comp = completions[indexPath.row]
            let req = MKLocalSearch.Request(completion: comp)
            MKLocalSearch(request: req).start { [weak self] resp, _ in
                guard let self = self, let item = resp?.mapItems.first else { return }
                let place = SavedPlaceItem(
                    id: UUID().uuidString,
                    name: item.name ?? comp.title,
                    address: comp.subtitle.isEmpty ? (item.placemark.title ?? "") : comp.subtitle,
                    latitude: item.placemark.coordinate.latitude,
                    longitude: item.placemark.coordinate.longitude,
                    category: "recent"
                )
                self.dismiss(animated: true) {
                    self.onSelectPlace?(place)
                }
            }
        } else {
            let list = showingSavedOnly ? PlacesStore.shared.saved : PlacesStore.shared.recent
            let item = list[indexPath.row]
            dismiss(animated: true) { [weak self] in
                self?.onSelectPlace?(item)
            }
        }
    }
}
