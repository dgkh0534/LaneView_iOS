import Foundation
import CoreLocation
import CoreGraphics
import ActivityKit

struct DetectedVehicle: Equatable {
    let id: Int
    /// -1 = left lane, 0 = center (ego) lane, +1 = right lane
    let laneOffset: Int
    /// 0.0 = very close (bottom), 1.0 = far (horizon)
    let normalizedDepth: CGFloat
    /// Estimated distance in meters
    let estimatedMeters: Int
    /// Normalized Vision bounding box (origin bottom-left 0..1)
    let visionBox: CGRect
}

struct OsmCameraNode: Equatable {
    let id: Int64
    let latitude: Double
    let longitude: Double
    let isSpeedCamera: Bool
    let maxspeed: Int?
}

struct OsmCoord: Equatable {
    let latitude: Double
    let longitude: Double
}

struct OsmRoadGeometry: Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let lanes: Int
    let isOneWay: Bool
    let isMajor: Bool
}

struct TelemetrySnapshot {
    var speedKmh: Int? = nil
    var speedLimitKmh: Int = 60
    var speedLimitSource: String = "Tự động"
    var speedLimitFromSign: Bool = false
    var lastSignTime: Date? = nil
    var gpsDetail: String = "Đang khóa GPS…"
    var currentLocation: CLLocation? = nil
    var courseDeg: Double = 0
    var accuracyM: Double = -1
    var hasValidGpsFix: Bool = false
    var autoLaneCount: Int = 3
    var osmTurnLanes: [String] = []
    var currentRoadName: String = ""
    var osmDataReady: Bool = false
    var osmNodes: [OsmCameraNode] = []
    var osmRoadGeometries: [OsmRoadGeometry] = []
    var nearbyCameraMeters: Int? = nil
    var aiCameraActive: Bool = false
    var aiStatusText: String = "AI Camera tắt"
    var detectedVehicles: [DetectedVehicle] = []
    var fcwWarning: Bool = false
    var liveActivityRunning: Bool = false
}

final class TelemetryStore {
    static let shared = TelemetryStore()
    static let didChangeNotification = Notification.Name("LaneViewProTelemetryDidChange")

    private let lock = NSLock()
    private var _snapshot = TelemetrySnapshot()
    private var currentActivity: Activity<LaneSpeedAttributes>?
    private var lastLiveUpdate: Date = .distantPast

    private init() {}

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
        let presets = [50, 60, 80, 100, 120]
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

    func toggleLiveActivity() {
        if currentActivity != nil {
            stopLiveActivity()
        } else {
            startLiveActivity()
        }
    }

    func startLiveActivity() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let snap = snapshot
        let state = LaneSpeedAttributes.ContentState(
            speedKmh: snap.speedKmh,
            minSafeDistanceM: SafeDistanceCalc.minSafeDistanceM(for: snap.speedKmh)
        )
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
            update { $0.liveActivityRunning = false }
        }
    }

    func stopLiveActivity() {
        guard let activity = currentActivity else { return }
        currentActivity = nil
        update { $0.liveActivityRunning = false }
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func pushLiveActivityIfNeeded(snap: TelemetrySnapshot, force: Bool) {
        guard let activity = currentActivity else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastLiveUpdate) < 0.9 { return }
        lastLiveUpdate = now
        let state = LaneSpeedAttributes.ContentState(
            speedKmh: snap.speedKmh,
            minSafeDistanceM: SafeDistanceCalc.minSafeDistanceM(for: snap.speedKmh)
        )
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await activity.update(content)
        }
    }
}
