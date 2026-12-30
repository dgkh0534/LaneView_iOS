import Foundation
import CoreLocation
import CoreGraphics
import ActivityKit

enum DetectedVehicleType: String, Equatable {
    case car = "Xe con"
    case motorbike = "Xe máy"
    case truck = "Xe tải"
    case bus = "Xe khách"
    case bicycle = "Xe đạp"

    var realWidthMeters: Double {
        switch self {
        case .car: return 1.82
        case .motorbike: return 0.78
        case .truck: return 2.45
        case .bus: return 2.50
        case .bicycle: return 0.68
        }
    }

    var shortLabel: String {
        return rawValue
    }
}

struct DetectedVehicle: Equatable {
    let id: Int
    /// -1 = left lane, 0 = center (ego) lane, +1 = right lane
    let laneOffset: Int
    /// Continuous lateral lane position in lane-widths (e.g. -1.0 left, 0.0 center, +1.0 right)
    let continuousLaneOffset: CGFloat
    /// 0.0 = very close (bottom), 1.0 = far (horizon)
    let normalizedDepth: CGFloat
    /// Estimated distance in meters
    let estimatedMeters: Int
    /// Normalized Vision bounding box (origin bottom-left 0..1)
    let visionBox: CGRect
    /// Classified vehicle type (Xe con, Xe máy, Xe tải, Xe khách, Xe đạp)
    let vehicleType: DetectedVehicleType
    /// True when rear brake lights are illuminated on this lead vehicle
    let isBraking: Bool
}

enum VnSignVisualKind: Equatable {
    case speedLimit(Int)
    case minSpeedLimit(Int)
    case stop
    case noEntry
    case noOvertaking
    case noLeftTurn
    case noRightTurn
    case noUTurn
    case noCars
    case noMoto
    case noTruck
    case noStopping
    case noParking
    case noHorn
    case pedestrianWarning
    case childrenWarning
    case curveWarning
    case trafficLightAhead
    case roadWork
    case speedBump
    case urbanStart
    case urbanEnd
    case endSpeedLimit
    case endAllProhibition
    case roundabout
    case cameraZone
    case genericWarning
    case genericProhibition
    case genericInfo
}

struct DetectedTrafficSign: Equatable {
    let id: String
    let kind: VnSignVisualKind
    let label: String
    /// 0 = info/mandatory (blue), 1 = warning (amber), 2 = prohibition/stop (red)
    let category: Int
    /// -1 = left roadside, +1 = right roadside
    let side: Int
    /// 0.0 = close, 1.0 = far
    let normalizedDepth: CGFloat
    /// Normalized Vision bounding box (origin bottom-left 0..1)
    let visionBox: CGRect
}

struct DetectedGantrySign: Equatable {
    let id: String
    let title: String
    let subtitle: String?
    /// true = expressway green (IE.414), false = highway blue (R.412 / R.415 / I.414)
    let isExpresswayGreen: Bool
    /// -1 = left lane panel, 0 = center panel, +1 = right lane panel
    let slot: Int
}

struct OsmCameraNode: Codable, Equatable {
    let id: Int64
    let latitude: Double
    let longitude: Double
    let isSpeedCamera: Bool
    let isRedLightCamera: Bool
    let maxspeed: Int?
}

struct OsmCoord: Codable, Equatable {
    let latitude: Double
    let longitude: Double
}

enum OsmSuperMapFeatureKind: String, Codable, Equatable {
    case crossing
    case trafficSignal
    case stopSign
    case giveWay
    case speedBump
    case miniRoundabout
    case speedCamera
    case redLightCamera
}

struct OsmSuperMapFeature: Codable, Equatable {
    let id: Int64
    let latitude: Double
    let longitude: Double
    let kind: OsmSuperMapFeatureKind
    var maxspeedKmh: Int? = nil
}

struct AdjacentLaneSafetyInfo: Equatable {
    /// Closest vehicle distance in meters on left adjacent lane (`nil` if clear)
    var leftClosestMeters: Int? = nil
    /// Closest vehicle distance in meters on right adjacent lane (`nil` if clear)
    var rightClosestMeters: Int? = nil
    /// UN R79 §5.6.4.7 required minimum safe lane-change gap in meters
    var requiredSafeGapMeters: Int = 25
    var leftLaneSafe: Bool = true
    var rightLaneSafe: Bool = true
}

struct OsmRoadGeometry: Codable, Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let lanes: Int
    let isOneWay: Bool
    let isMajor: Bool
    let layer: Int
    let isBridge: Bool
    let isTunnel: Bool
    let highwayType: String
    let name: String
    let turnLanes: [String]
    let maxspeedKmh: Int?
    let isRoundabout: Bool
    let noMotorbike: Bool
    let noCar: Bool

    init(
        id: Int64,
        coordinates: [OsmCoord],
        lanes: Int,
        isOneWay: Bool,
        isMajor: Bool,
        layer: Int,
        isBridge: Bool,
        isTunnel: Bool,
        highwayType: String,
        name: String,
        turnLanes: [String],
        maxspeedKmh: Int? = nil,
        isRoundabout: Bool = false,
        noMotorbike: Bool = false,
        noCar: Bool = false
    ) {
        self.id = id
        self.coordinates = coordinates
        self.lanes = lanes
        self.isOneWay = isOneWay
        self.isMajor = isMajor
        self.layer = layer
        self.isBridge = isBridge
        self.isTunnel = isTunnel
        self.highwayType = highwayType
        self.name = name
        self.turnLanes = turnLanes
        self.maxspeedKmh = maxspeedKmh
        self.isRoundabout = isRoundabout
        self.noMotorbike = noMotorbike
        self.noCar = noCar
    }

    private enum CodingKeys: String, CodingKey {
        case id, coordinates, lanes, isOneWay, isMajor, layer, isBridge, isTunnel, highwayType, name, turnLanes
        case maxspeedKmh, isRoundabout, noMotorbike, noCar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int64.self, forKey: .id)
        coordinates = try c.decode([OsmCoord].self, forKey: .coordinates)
        lanes = try c.decode(Int.self, forKey: .lanes)
        isOneWay = try c.decode(Bool.self, forKey: .isOneWay)
        isMajor = try c.decode(Bool.self, forKey: .isMajor)
        layer = try c.decode(Int.self, forKey: .layer)
        isBridge = try c.decode(Bool.self, forKey: .isBridge)
        isTunnel = try c.decode(Bool.self, forKey: .isTunnel)
        highwayType = try c.decode(String.self, forKey: .highwayType)
        name = try c.decode(String.self, forKey: .name)
        turnLanes = (try? c.decode([String].self, forKey: .turnLanes)) ?? []
        maxspeedKmh = try? c.decodeIfPresent(Int.self, forKey: .maxspeedKmh)
        isRoundabout = (try? c.decodeIfPresent(Bool.self, forKey: .isRoundabout)) ?? false
        noMotorbike = (try? c.decodeIfPresent(Bool.self, forKey: .noMotorbike)) ?? false
        noCar = (try? c.decodeIfPresent(Bool.self, forKey: .noCar)) ?? false
    }
}

enum OsmAreaKind: String, Codable, Equatable {
    case building
    case water
    case park
}

struct OsmAreaPolygon: Codable, Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let kind: OsmAreaKind
    let heightMeters: Double
    let isRibbon: Bool
    let ribbonWidthM: Double
    let name: String
}

struct TelemetrySnapshot {
    var speedKmh: Int? = nil
    var speedLimitKmh: Int = 60
    var minSpeedLimitKmh: Int? = nil
    var lastMinSpeedSignTime: Date? = nil
    var speedLimitSource: String = "Tự động"
    var speedLimitFromSign: Bool = false
    var lastSignTime: Date? = nil
    var gpsDetail: String = "Đang khóa GPS…"
    var currentLocation: CLLocation? = nil
    var courseDeg: Double = 0
    var accuracyM: Double = -1
    var hasValidGpsFix: Bool = false
    var autoLaneCount: Int = 3
    var visualLaneCount: Int? = nil
    var osmTurnLanes: [String] = []
    var currentRoadName: String = ""
    var osmDataReady: Bool = false
    var osmNodes: [OsmCameraNode] = []
    var osmRoadGeometries: [OsmRoadGeometry] = []
    var osmSuperMapFeatures: [OsmSuperMapFeature] = []
    var osmAreaPolygons: [OsmAreaPolygon] = []
    var hdTiles: [PrecomputedHdTile] = []
    var hdTileRevision: Int = 0
    var snappedCoordinate: CLLocationCoordinate2D? = nil
    var snappedLaneIndex: Int? = nil
    var snappedTurnPermissions: [String] = []
    var nearbyCameraMeters: Int? = nil
    var nearbyCameraIsRedLight: Bool = false
    var aiCameraActive: Bool = false
    var aiStatusText: String = "AI Camera tắt"
    var detectedVehicles: [DetectedVehicle] = []
    var detectedSigns: [DetectedTrafficSign] = []
    var detectedGantryBoards: [DetectedGantrySign] = []
    var neuralDepthActive: Bool = false
    var laneSegmentationActive: Bool = false
    var adjacentLaneSafety: AdjacentLaneSafetyInfo = AdjacentLaneSafetyInfo()
    var upcomingSpeedLimitKmh: Int? = nil
    var upcomingSpeedLimitDistM: Int? = nil
    var aiZoomFactor: Double = 1.0
    var isNightVisionActive: Bool = false
    var thermalStatusLabel: String? = nil
    var isDashcamFeedActive: Bool = false
    var dashcamProtocolLabel: String? = nil
    var egoAccelerationMps2: Double = 0.0
    var egoBrakingActive: Bool = false
    var egoHardBraking: Bool = false
    var fcwWarning: Bool = false
    var leadVehicleBraking: Bool = false
    /// Live Time-To-Collision (seconds) when rapidly closing on lead vehicle
    var leadTtcSeconds: Double? = nil
    /// Front Vehicle Start Alert (FVSA): true briefly when lead car pulls away while ego is stopped
    var fvsaLeadDeparted: Bool = false
    /// Vulnerable Road User (VRU): pedestrian detected directly in forward ego corridor
    var pedestrianWarning: Bool = false
    /// Driver Fatigue & Attention Monitor alert text (continuous driving >= 2h or repeated weaving LDW)
    var fatigueWarningText: String? = nil
    var continuousDriveMinutes: Int = 0
    /// Priority-queued Vietnamese ADAS voice cue for PhoneViewController speech synthesizer
    var aiVoiceCue: String? = nil
    var aiVoiceCueId: Int = 0
    var aiVoicePriority: Int = 0
    var aiHorizonY: CGFloat = 0.52
    var aiCameraCalibrated: Bool = false
    var aiCalibrationProgress: Double = 0.0
    /// -1.0 = sharp left curve, 0.0 = straight, +1.0 = sharp right curve
    var roadCurvature: CGFloat = 0.0
    /// -1 = drifting left out of lane, 0 = centered, +1 = drifting right out of lane
    var ldwDirection: Int = 0
    /// Live YOLO11s traffic light state ("Đỏ", "Vàng", "Xanh")
    var aiTrafficLightState: String? = nil
    /// Recognized VN traffic sign alert (e.g. "Khu đông dân cư", "Hết KĐDC", "STOP")
    var aiSignAlertText: String? = nil
    /// 0 = info/mandatory (blue), 1 = warning (amber), 2 = prohibition/stop (red)
    var aiSignAlertCategory: Int = 0
    var liveActivityRunning: Bool = false
    var navVehicleMode: NavigationVehicleMode = .car
    var navTurnDirection: Int = 0
    var navTurnDistanceMeters: Int? = nil
    var navTurnInstruction: String? = nil
    var sectionAverageSpeedKmh: Int? = nil
    /// Live Trip Telemetry (distance km, max speed, avg moving speed, active drive seconds, overspeed count)
    var tripDistanceMeters: Double = 0
    var tripMaxSpeedKmh: Int = 0
    var tripMovingSeconds: TimeInterval = 0
    var tripOverspeedCount: Int = 0
}

final class TelemetryStore {
    static let shared = TelemetryStore()
    static let didChangeNotification = Notification.Name("LaneViewProTelemetryDidChange")

    private let lock = NSLock()
    private var _snapshot = TelemetrySnapshot()
    private var currentActivity: Activity<LaneSpeedAttributes>?
    private var lastLiveUpdate: Date = .distantPast
    private var lastLiveAlertCritical: Bool = false
    private let liveActivityPrefKey = "lv_live_activity_enabled_v1"

    private init() {
        syncExistingLiveActivitiesOnLaunch()
    }

    private func syncExistingLiveActivitiesOnLaunch() {
        let existing = Activity<LaneSpeedAttributes>.activities
        let prefEnabled = UserDefaults.standard.bool(forKey: liveActivityPrefKey)
        if !prefEnabled {
            // User toggled Dynamic Island OFF -> immediately purge any orphaned Live Activities
            _snapshot.liveActivityRunning = false
            currentActivity = nil
            if !existing.isEmpty {
                Task.detached(priority: .userInitiated) {
                    for act in existing {
                        await act.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
        } else if let first = existing.first {
            currentActivity = first
            _snapshot.liveActivityRunning = true
            // End any extra duplicate activities
            let extras = Array(existing.dropFirst())
            if !extras.isEmpty {
                Task.detached(priority: .utility) {
                    for act in extras {
                        await act.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
        } else {
            _snapshot.liveActivityRunning = false
            currentActivity = nil
        }
    }

    var snapshot: TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    func update(_ block: (inout TelemetrySnapshot) -> Void) {
        lock.lock()
        block(&_snapshot)
        let snap = _snapshot
        lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: TelemetryStore.didChangeNotification, object: nil)
            self.pushLiveActivityIfNeeded(snap: snap, force: false)
        }
    }

    func cycleSpeedLimit() {
        let presets = [40, 50, 60, 70, 80, 90, 100, 120]
        update { snap in
            if let idx = presets.firstIndex(of: snap.speedLimitKmh) {
                snap.speedLimitKmh = presets[(idx + 1) % presets.count]
            } else {
                snap.speedLimitKmh = 60
            }
            snap.speedLimitFromSign = false
            snap.speedLimitSource = "Thủ công"
        }
    }

    func resetTripStats() {
        update { snap in
            snap.tripDistanceMeters = 0
            snap.tripMaxSpeedKmh = 0
            snap.tripMovingSeconds = 0
            snap.tripOverspeedCount = 0
        }
    }

    func setLiveActivityEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: liveActivityPrefKey)
        if enabled {
            startLiveActivity()
        } else {
            stopLiveActivity()
        }
    }

    func toggleLiveActivity() {
        let isRunning = (currentActivity != nil) || !Activity<LaneSpeedAttributes>.activities.isEmpty
        setLiveActivityEnabled(!isRunning)
    }

    func startLiveActivity() {
        UserDefaults.standard.set(true, forKey: liveActivityPrefKey)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            update { $0.liveActivityRunning = false }
            return
        }

        // Clean up any stale/duplicate activities before creating a fresh one
        let existing = Activity<LaneSpeedAttributes>.activities
        if !existing.isEmpty {
            Task.detached(priority: .userInitiated) {
                for act in existing {
                    await act.end(nil, dismissalPolicy: .immediate)
                }
            }
        }

        let snap = snapshot
        let state = makeLiveActivityState(from: snap)
        lastLiveAlertCritical = state.isAlertCritical
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            let activity = try Activity<LaneSpeedAttributes>.request(
                attributes: LaneSpeedAttributes(),
                content: content,
                pushType: nil
            )
            currentActivity = activity
            lastLiveUpdate = Date()
            update { $0.liveActivityRunning = true }
        } catch {
            currentActivity = nil
            update { $0.liveActivityRunning = false }
        }
    }

    func stopLiveActivity() {
        UserDefaults.standard.set(false, forKey: liveActivityPrefKey)
        let tracked = currentActivity
        currentActivity = nil
        update { $0.liveActivityRunning = false }

        // Always end EVERY active Live Activity (including orphaned ones from prior app sessions)
        let allActivities = Activity<LaneSpeedAttributes>.activities
        Task.detached(priority: .userInitiated) {
            var endedIds = Set<String>()
            if let act = tracked {
                endedIds.insert(act.id)
                await act.end(nil, dismissalPolicy: .immediate)
            }
            for act in allActivities where !endedIds.contains(act.id) {
                await act.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Synchronously dismisses all Dynamic Island Live Activities when the user swipes the app closed.
    func endAllLiveActivitiesForTermination() {
        currentActivity = nil
        let allActivities = Activity<LaneSpeedAttributes>.activities
        guard !allActivities.isEmpty else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .high) {
            for act in allActivities {
                await act.end(nil, dismissalPolicy: .immediate)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.2)
    }

    private func makeLiveActivityState(from snap: TelemetrySnapshot) -> LaneSpeedAttributes.ContentState {
        let v = snap.speedKmh ?? 0
        let overspeed = v > snap.speedLimitKmh && v > 0
        let isCritical = snap.fcwWarning || snap.pedestrianWarning
        var banner: String? = nil
        if snap.fcwWarning {
            banner = "Va chạm!"
        } else if snap.pedestrianWarning {
            banner = "Người đi bộ!"
        } else if snap.aiTrafficLightState == "Đỏ" {
            banner = "Đèn đỏ phía trước"
        } else if snap.leadVehicleBraking {
            banner = "Xe trước đang phanh"
        } else if let cam = snap.nearbyCameraMeters, cam <= 500 {
            banner = snap.nearbyCameraIsRedLight ? "Cam đèn đỏ \(cam)m" : "Camera \(cam)m"
        } else if let minSpd = snap.minSpeedLimitKmh, v > 0 && v < minSpd {
            banner = "Dưới tối thiểu \(minSpd) km/h"
        } else if let board = snap.detectedGantryBoards.first {
            banner = board.title
        } else if snap.navTurnDirection != 0, let d = snap.navTurnDistanceMeters, d <= 300 {
            banner = (snap.navTurnDirection < 0 ? "Rẽ trái " : "Rẽ phải ") + "\(d)m"
        }
        return LaneSpeedAttributes.ContentState(
            speedKmh: snap.speedKmh,
            minSafeDistanceM: SafeDistanceCalc.minSafeDistanceM(for: snap.speedKmh),
            isOverspeed: overspeed,
            speedLimitKmh: snap.speedLimitKmh,
            minSpeedLimitKmh: snap.minSpeedLimitKmh,
            nearbyCameraMeters: snap.nearbyCameraMeters,
            alertBanner: banner,
            isAlertCritical: isCritical
        )
    }

    private func pushLiveActivityIfNeeded(snap: TelemetrySnapshot, force: Bool) {
        guard let activity = currentActivity else { return }
        let state = makeLiveActivityState(from: snap)
        let criticalEdge = state.isAlertCritical && !lastLiveAlertCritical
        let now = Date()
        if !force && !criticalEdge && now.timeIntervalSince(lastLiveUpdate) < 0.9 { return }
        lastLiveUpdate = now
        lastLiveAlertCritical = state.isAlertCritical
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await activity.update(content)
        }
    }
}


enum EgoVehicleBodyStyle: Equatable {
    case sedan
    case suv
    case pickup
    case motorbike
}

enum VehiclePreset: String, CaseIterable {
    case hondaCityRS = "Honda City RS"
    case mazdaCX8Deluxe = "Mazda CX-8 Deluxe"
    case fordRangerXLS = "Ford Ranger XLS"
    case hondaCivicRS = "Honda Civic RS"
    case custom = "Tự nhập"

    var bodyStyle: EgoVehicleBodyStyle {
        switch self {
        case .mazdaCX8Deluxe: return .suv
        case .fordRangerXLS: return .pickup
        case .hondaCityRS, .hondaCivicRS, .custom: return .sedan
        }
    }

    var defaultCameraToBumperM: Double {
        switch self {
        case .hondaCityRS: return 1.80
        case .mazdaCX8Deluxe: return 2.10
        case .fordRangerXLS: return 2.20
        case .hondaCivicRS: return 1.95
        case .custom: return 1.80
        }
    }

    var defaultCameraHeightM: Double {
        switch self {
        case .hondaCityRS: return 1.22
        case .mazdaCX8Deluxe: return 1.45
        case .fordRangerXLS: return 1.62
        case .hondaCivicRS: return 1.18
        case .custom: return 1.25
        }
    }

    var specLabel: String {
        switch self {
        case .hondaCityRS: return "Honda City RS (1.8m)"
        case .mazdaCX8Deluxe: return "Mazda CX-8 Deluxe (2.1m)"
        case .fordRangerXLS: return "Ford Ranger XLS (2.2m)"
        case .hondaCivicRS: return "Honda Civic RS (1.95m)"
        case .custom: return "Tự nhập khoảng cách (m)…"
        }
    }
}

final class VehicleProfileStore {
    static let shared = VehicleProfileStore()
    private let presetKey = "lv154_vehicle_preset"
    private let offsetKey = "lv154_cam_bumper_m"

    private init() {}

    var selectedPreset: VehiclePreset {
        get {
            guard let raw = UserDefaults.standard.string(forKey: presetKey),
                  let preset = VehiclePreset(rawValue: raw) else {
                return .hondaCityRS
            }
            return preset
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: presetKey)
            if newValue != .custom {
                UserDefaults.standard.set(newValue.defaultCameraToBumperM, forKey: offsetKey)
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: TelemetryStore.didChangeNotification, object: nil)
            }
        }
    }

    var cameraToBumperMeters: Double {
        get {
            if UserDefaults.standard.object(forKey: offsetKey) == nil {
                return selectedPreset.defaultCameraToBumperM
            }
            let val = UserDefaults.standard.double(forKey: offsetKey)
            return max(0.5, min(3.5, val))
        }
        set {
            let clamped = max(0.5, min(3.5, newValue))
            UserDefaults.standard.set(VehiclePreset.custom.rawValue, forKey: presetKey)
            UserDefaults.standard.set(clamped, forKey: offsetKey)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: TelemetryStore.didChangeNotification, object: nil)
            }
        }
    }

    var formattedOffset: String {
        let v = cameraToBumperMeters
        let hundredths = Int((v * 100).rounded())
        if hundredths % 10 == 0 {
            return String(format: "%.1fm", v)
        }
        return String(format: "%.2fm", v)
    }

    var summaryTitle: String {
        if selectedPreset == .custom {
            return "Tự nhập • \(formattedOffset)"
        }
        return "\(selectedPreset.rawValue) • \(formattedOffset)"
    }
}
