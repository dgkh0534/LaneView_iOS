import Foundation
import ActivityKit

struct TelemetrySnapshot {
    var speedKmh: Int? = nil
    var gpsDetail: String = "Đang chờ GPS"
    var demoMode: Bool = false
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

    func toggleDemo() {
        update { snap in
            snap.demoMode.toggle()
        }
        pushLiveActivityIfNeeded(snap: snapshot, force: true)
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
        let activeSpeed = snap.demoMode ? 64 : snap.speedKmh
        let state = LaneSpeedAttributes.ContentState(
            speedKmh: activeSpeed,
            minSafeDistanceM: SafeDistanceCalc.minSafeDistanceM(for: activeSpeed)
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
        let activeSpeed = snap.demoMode ? 64 : snap.speedKmh
        let state = LaneSpeedAttributes.ContentState(
            speedKmh: activeSpeed,
            minSafeDistanceM: SafeDistanceCalc.minSafeDistanceM(for: activeSpeed)
        )
        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await activity.update(content)
        }
    }
}
