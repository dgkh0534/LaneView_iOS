import Foundation
import CoreLocation

final class UrbanGpsEngine: NSObject, CLLocationManagerDelegate {
    static let shared = UrbanGpsEngine()

    private let manager = CLLocationManager()
    private var started = false
    private var smoothSpeedMs: Double = 0
    private var lastLocation: CLLocation?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        guard !started else { return }
        started = true
        let status = manager.authorizationStatus
        if status == .notDetermined {
            manager.requestAlwaysAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            beginUpdates()
        }
    }

    private func beginUpdates() {
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") != nil {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            beginUpdates()
            TelemetryStore.shared.update { $0.gpsDetail = "Đang khóa vệ tinh GPS…" }
        case .denied, .restricted:
            TelemetryStore.shared.update { $0.gpsDetail = "Chưa cấp quyền Vị trí" }
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let acc = loc.horizontalAccuracy
        if acc < 0 || acc > 65 {
            TelemetryStore.shared.update { $0.gpsDetail = "Tín hiệu GPS yếu (±\(Int(max(0, acc)))m)" }
            return
        }

        var rawSpeedMs = loc.speed
        if rawSpeedMs < 0, let prev = lastLocation {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt >= 0.4 && dt <= 4.0 {
                let d = loc.distance(from: prev)
                rawSpeedMs = d / dt
            }
        }
        lastLocation = loc

        if rawSpeedMs < 0 { rawSpeedMs = 0 }
        let kmhRaw = rawSpeedMs * 3.6
        if kmhRaw < 2.2 {
            smoothSpeedMs = 0
        } else if smoothSpeedMs < 0.5 {
            smoothSpeedMs = rawSpeedMs
        } else {
            smoothSpeedMs = smoothSpeedMs * 0.45 + rawSpeedMs * 0.55
        }

        let finalKmh = Int((smoothSpeedMs * 3.6).rounded())
        TelemetryStore.shared.update { snap in
            snap.speedKmh = finalKmh
            snap.gpsDetail = "GPS ±\(Int(acc.rounded()))m"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        TelemetryStore.shared.update { $0.gpsDetail = "Đang tìm lại GPS…" }
    }
}
