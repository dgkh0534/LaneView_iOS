import UIKit
import Foundation
import CoreLocation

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

enum HeadlightBeamMode: Int, CaseIterable {
    case auto = 0
    case lowBeam = 1
    case highBeam = 2
    case off = 3

    var label: String {
        switch self {
        case .auto: return "Tự động"
        case .lowBeam: return "Đèn Cốt (Chiếu gần)"
        case .highBeam: return "Đèn Pha (Chiếu xa)"
        case .off: return "Tắt (DRL)"
        }
    }

    var shortTag: String {
        switch self {
        case .auto: return "AUTO"
        case .lowBeam: return "CỐT"
        case .highBeam: return "PHA"
        case .off: return "DRL"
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
    private static let autoOpticalZoomKey = "lv280_auto_optical_zoom"
    private static let coolThermalModeKey = "lv281_cool_thermal_mode"
    private static let useWifiDashcamKey = "lv290_use_wifi_dashcam"
    private static let dashcamHostKey = "lv290_dashcam_host"
    private static let dashcamCustomUrlKey = "lv290_dashcam_custom_url"
    private static let dashcamLastProtoKey = "lv292_dashcam_last_proto"
    private static let dashcamLastUrlKey = "lv292_dashcam_last_url"
    private static let headlightModeKey = "lv300_headlight_mode"
    private static let nightAntiGlareKey = "lv330_night_anti_glare"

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

    static var autoOpticalZoom: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoOpticalZoomKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: autoOpticalZoomKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: autoOpticalZoomKey) }
    }

    static var coolThermalMode: Bool {
        get {
            if UserDefaults.standard.object(forKey: coolThermalModeKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: coolThermalModeKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: coolThermalModeKey) }
    }

    static var useWifiDashcam: Bool {
        get { UserDefaults.standard.bool(forKey: useWifiDashcamKey) }
        set { UserDefaults.standard.set(newValue, forKey: useWifiDashcamKey) }
    }

    static var dashcamHost: String {
        get {
            let s = UserDefaults.standard.string(forKey: dashcamHostKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? "192.168.1.1" : s
        }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: dashcamHostKey) }
    }

    static var dashcamCustomUrl: String {
        get { UserDefaults.standard.string(forKey: dashcamCustomUrlKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: dashcamCustomUrlKey) }
    }

    static var dashcamLastWorkingProto: String {
        get { UserDefaults.standard.string(forKey: dashcamLastProtoKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: dashcamLastProtoKey) }
    }

    static var dashcamLastWorkingUrl: String {
        get { UserDefaults.standard.string(forKey: dashcamLastUrlKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: dashcamLastUrlKey) }
    }

    static var headlightMode: HeadlightBeamMode {
        get { HeadlightBeamMode(rawValue: UserDefaults.standard.integer(forKey: headlightModeKey)) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: headlightModeKey) }
    }

    static var nightAntiGlareDimming: Bool {
        get {
            if UserDefaults.standard.object(forKey: nightAntiGlareKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: nightAntiGlareKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: nightAntiGlareKey) }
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

// MARK: - Persistent User Alerts & Offline Vietnam Expressway Cameras (v2.8.0)
struct SavedUserAlert: Codable, Equatable {
    let id: String
    let kindRaw: String
    let latitude: Double
    let longitude: Double
    let subtitle: String
    let createdAt: Date
}

final class UserAlertStore {
    static let shared = UserAlertStore()
    private let key = "lv280_user_alerts"
    private let lock = NSLock()

    private init() {}

    var alerts: [SavedUserAlert] {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = UserDefaults.standard.data(forKey: key),
                  let arr = try? JSONDecoder().decode([SavedUserAlert].self, from: data) else { return [] }
            return arr
        }
        set {
            lock.lock(); defer { lock.unlock() }
            if let data = try? JSONEncoder().encode(Array(newValue.prefix(120))) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func add(_ alert: SavedUserAlert) {
        var list = alerts.filter { $0.id != alert.id }
        list.insert(alert, at: 0)
        alerts = list
    }

    func remove(id: String) {
        alerts = alerts.filter { $0.id != id }
    }

    func clearAll() {
        lock.lock(); defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key)
    }

    func asCameraNodes() -> [OsmCameraNode] {
        var result: [OsmCameraNode] = []
        for (idx, item) in alerts.enumerated() {
            let isSpeed = (item.kindRaw == "Camera tốc độ")
            let isRed = (item.kindRaw == "Camera đèn đỏ")
            guard isSpeed || isRed else { continue }
            let synthId = Int64(-900_000 - idx)
            result.append(OsmCameraNode(
                id: synthId,
                latitude: item.latitude,
                longitude: item.longitude,
                isSpeedCamera: isSpeed,
                isRedLightCamera: isRed,
                maxspeed: nil
            ))
        }
        return result
    }
}

enum VietnamOfflineCameras {
    /// Curated offline fallback coordinates for major Vietnamese expressways, tunnels & arterial camera corridors.
    /// Negative IDs prevent collisions with live Overpass OSM node IDs.
    static let nodes: [OsmCameraNode] = [
        // TP.HCM — Phạm Văn Đồng, Mai Chí Thọ, Võ Nguyên Giáp, Hầm Thủ Thiêm
        OsmCameraNode(id: -1001, latitude: 10.8234, longitude: 106.7165, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -1002, latitude: 10.8318, longitude: 106.7310, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -1003, latitude: 10.7745, longitude: 106.7268, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 60),
        OsmCameraNode(id: -1004, latitude: 10.7712, longitude: 106.7096, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 60),
        OsmCameraNode(id: -1005, latitude: 10.7932, longitude: 106.7541, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -1006, latitude: 10.8058, longitude: 106.7629, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -1007, latitude: 10.7905, longitude: 106.7340, isSpeedCamera: false, isRedLightCamera: true, maxspeed: 60),
        OsmCameraNode(id: -1008, latitude: 10.7789, longitude: 106.7485, isSpeedCamera: true, isRedLightCamera: true, maxspeed: 60),
        // TP.HCM — Cao tốc Long Thành – Dầu Giây (CT01)
        OsmCameraNode(id: -1011, latitude: 10.7998, longitude: 106.7875, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 120),
        OsmCameraNode(id: -1012, latitude: 10.7962, longitude: 106.8421, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 120),
        OsmCameraNode(id: -1013, latitude: 10.8154, longitude: 106.9234, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 120),
        OsmCameraNode(id: -1014, latitude: 10.9025, longitude: 107.0168, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 120),
        // TP.HCM — Trung Lương – Mỹ Thuận (CT01)
        OsmCameraNode(id: -1021, latitude: 10.6924, longitude: 106.5642, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -1022, latitude: 10.5685, longitude: 106.4890, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -1023, latitude: 10.4278, longitude: 106.3426, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -1024, latitude: 10.3540, longitude: 106.1732, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 90),
        // Hà Nội — Vành đai 3 trên cao, Võ Chí Công, Pháp Vân – Cầu Giẽ
        OsmCameraNode(id: -2001, latitude: 21.0285, longitude: 105.7812, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -2002, latitude: 20.9942, longitude: 105.8025, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -2003, latitude: 20.9718, longitude: 105.8390, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -2004, latitude: 21.0695, longitude: 105.8054, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -2005, latitude: 21.0890, longitude: 105.8142, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -2006, latitude: 20.9380, longitude: 105.8535, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -2007, latitude: 20.8421, longitude: 105.9022, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -2008, latitude: 20.7310, longitude: 105.9255, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 100),
        OsmCameraNode(id: -2009, latitude: 21.0245, longitude: 105.8412, isSpeedCamera: false, isRedLightCamera: true, maxspeed: 50),
        // Đà Nẵng — Cầu Rồng, Nguyễn Văn Linh, QL1A tránh Nam Hải Vân
        OsmCameraNode(id: -3001, latitude: 16.0611, longitude: 108.2275, isSpeedCamera: false, isRedLightCamera: true, maxspeed: 50),
        OsmCameraNode(id: -3002, latitude: 16.0604, longitude: 108.2102, isSpeedCamera: false, isRedLightCamera: true, maxspeed: 50),
        OsmCameraNode(id: -3003, latitude: 16.0468, longitude: 108.1650, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80),
        OsmCameraNode(id: -3004, latitude: 16.1102, longitude: 108.1325, isSpeedCamera: true, isRedLightCamera: false, maxspeed: 80)
    ]
}


// MARK: - Smart Intersection Traffic Light Cycle Memory (v4.1.0)
final class TrafficLightCycleMemory {
    static let shared = TrafficLightCycleMemory()

    struct CycleRecord: Codable {
        var avgRedSec: Double
        var avgGreenSec: Double
        var samples: Int
        var updatedAt: Date
    }

    private let queue = DispatchQueue(label: "vn.laneview.trafficLightCycle", qos: .utility)
    private let storageKey = "LaneView.TrafficLightCycleMemory.v1"
    private var records: [String: CycleRecord] = [:]
    private var activeCellKey: String?
    private var activePhase: String?
    private var activePhaseStart: Date?

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: CycleRecord].self, from: data) {
            records = decoded
        }
    }

    private func cellKey(lat: Double, lon: Double) -> String {
        let rLat = Int((lat * 3000.0).rounded()) // ~35m grid cell
        let rLon = Int((lon * 3000.0).rounded())
        return "\(rLat)_\(rLon)"
    }

    func observe(lat: Double, lon: Double, state: String) {
        let normalized = state.lowercased()
        guard normalized == "red" || normalized == "green" else { return }
        let key = cellKey(lat: lat, lon: lon)
        let now = Date()
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.activeCellKey == key, let prevPhase = self.activePhase, let prevStart = self.activePhaseStart {
                if prevPhase != normalized {
                    let dur = now.timeIntervalSince(prevStart)
                    if dur >= 8.0 && dur <= 120.0 {
                        var rec = self.records[key] ?? CycleRecord(avgRedSec: 35.0, avgGreenSec: 35.0, samples: 0, updatedAt: now)
                        let w = min(0.4, 1.0 / Double(rec.samples + 2))
                        if prevPhase == "red" {
                            rec.avgRedSec = rec.avgRedSec * (1.0 - w) + dur * w
                        } else {
                            rec.avgGreenSec = rec.avgGreenSec * (1.0 - w) + dur * w
                        }
                        rec.samples += 1
                        rec.updatedAt = now
                        self.records[key] = rec
                        if let data = try? JSONEncoder().encode(self.records) {
                            UserDefaults.standard.set(data, forKey: self.storageKey)
                        }
                    }
                    self.activePhase = normalized
                    self.activePhaseStart = now
                }
            } else {
                self.activeCellKey = key
                self.activePhase = normalized
                self.activePhaseStart = now
            }
        }
    }

    func estimatedRemainingSeconds(lat: Double, lon: Double, currentState: String) -> Int? {
        let normalized = currentState.lowercased()
        guard normalized == "red" || normalized == "green" else { return nil }
        let key = cellKey(lat: lat, lon: lon)
        return queue.sync {
            guard let rec = records[key], rec.samples >= 1,
                  activeCellKey == key, activePhase == normalized, let started = activePhaseStart else {
                return nil
            }
            let expected = (normalized == "red") ? rec.avgRedSec : rec.avgGreenSec
            let rem = expected - Date().timeIntervalSince(started)
            return max(1, Int(rem.rounded()))
        }
    }
}


// MARK: - Time-Aware Vietnam QCVN Restriction Filter (v4.2.0)
enum TimeAwareQcvnFilter {
    /// Returns true during standard Vietnam / HCMC peak restriction windows (06:00-09:00 and 16:00-20:00).
    static func isPeakRestrictionHour(at date: Date = Date()) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return (hour >= 6 && hour < 9) || (hour >= 16 && hour < 20)
    }

    static func activeRestrictionBadgeText(at date: Date = Date()) -> String {
        return isPeakRestrictionHour(at: date) ? "Giờ cao điểm (Cấm rẽ/Ô tô hiệu lực)" : "Ngoài giờ cấm"
    }
}
