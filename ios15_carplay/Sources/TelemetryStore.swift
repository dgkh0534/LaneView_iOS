import Foundation

enum HeadlightMode: Int, CaseIterable {
    case auto = 0
    case low = 1
    case high = 2
    case off = 3

    var label: String {
        switch self {
        case .auto: return "Đèn: Auto"
        case .low: return "Đèn cốt"
        case .high: return "Đèn pha"
        case .off: return "Tắt đèn"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .low: return "Cốt"
        case .high: return "Pha"
        case .off: return "Tắt"
        }
    }
}

enum CameraFeedMode: Int, CaseIterable {
    case pip = 0
    case split = 1
    case hidden = 2

    var label: String {
        switch self {
        case .pip: return "Cam: PiP"
        case .split: return "Cam: 50/50"
        case .hidden: return "Cam: Ẩn"
        }
    }
}

struct TelemetrySnapshot {
    var speedKmh: Int? = nil
    var gpsDetail: String = "Đang chờ GPS"
    var leadDistanceM: Int? = nil
    var caution: Bool = false
    var demoMode: Bool = false
    var headlightMode: HeadlightMode = .auto
    var cameraFeedMode: CameraFeedMode = .pip
    var cameraConnected: Bool = false
    var cameraStatus: String = "Chưa kết nối cam"
    var cameraStreamURL: String = "http://192.168.1.1:8080/?action=stream"
    var scanning: Bool = false
    var discoverySummary: String = ""
    var discoveryLog: String = ""
}

final class TelemetryStore {
    static let shared = TelemetryStore()
    static let didChangeNotification = Notification.Name("LaneViewTelemetryDidChange")

    private let lock = NSLock()
    private var _snapshot = TelemetrySnapshot()

    private init() {}

    var snapshot: TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    func update(_ block: (inout TelemetrySnapshot) -> Void) {
        lock.lock()
        block(&_snapshot)
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: TelemetryStore.didChangeNotification, object: nil)
        }
    }

    func toggleDemo() {
        update { snap in
            snap.demoMode.toggle()
        }
    }

    func cycleHeadlightMode() {
        update { snap in
            let all = HeadlightMode.allCases
            let nextIdx = (snap.headlightMode.rawValue + 1) % all.count
            snap.headlightMode = all[nextIdx]
        }
    }

    func cycleCameraFeedMode() {
        update { snap in
            let all = CameraFeedMode.allCases
            let nextIdx = (snap.cameraFeedMode.rawValue + 1) % all.count
            snap.cameraFeedMode = all[nextIdx]
        }
    }

    static func minSafeDistanceM(for speedKmh: Int?) -> Int? {
        guard let v = speedKmh, v > 0 else { return nil }
        if v < 60 { return max(10, Int((Double(v) * 0.55).rounded())) }
        if v == 60 { return 35 }
        if v <= 80 { return 55 }
        if v <= 100 { return 70 }
        return 100
    }
}
