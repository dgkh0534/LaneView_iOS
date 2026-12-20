import Foundation
import CoreLocation

final class UrbanGpsEngine: NSObject, CLLocationManagerDelegate {
    static let shared = UrbanGpsEngine()

    private let manager = CLLocationManager()
    private var started = false
    private var smoothSpeedMs: Double = 0
    private var lastValidLocation: CLLocation?
    private var lastHeadingDeg: Double = 0

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.headingFilter = 3
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        guard !started else { return }
        started = true
        let status = manager.authorizationStatus
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            beginUpdates()
        }
    }

    func requestFreshLocation() {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            beginUpdates()
            manager.requestLocation()
        } else if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    private func beginUpdates() {
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") != nil,
           manager.authorizationStatus == .authorizedAlways {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            manager.startUpdatingHeading()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            beginUpdates()
            TelemetryStore.shared.update { $0.gpsDetail = "Đang khóa GPS…" }
        case .denied, .restricted:
            TelemetryStore.shared.update {
                $0.gpsDetail = "Chưa cấp quyền Vị trí"
                $0.hasValidGpsFix = false
            }
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let deg = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        if deg >= 0 {
            lastHeadingDeg = deg
            // Only overwrite course when stationary so driving course takes priority
            if smoothSpeedMs < 1.2 {
                TelemetryStore.shared.update { snap in
                    snap.courseDeg = deg
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }

        // Reject stale cached fixes (> 8 seconds old)
        let age = abs(loc.timestamp.timeIntervalSinceNow)
        if age > 8.0 { return }

        let acc = loc.horizontalAccuracy
        // Reject invalid or very poor fixes (> 45m)
        if acc < 0 || acc > 45 {
            TelemetryStore.shared.update {
                $0.gpsDetail = "GPS yếu (±\(Int(max(0, acc)))m)"
                $0.accuracyM = acc
            }
            return
        }

        // Compute speed cleanly
        var rawSpeedMs = loc.speed
        if rawSpeedMs < 0, let prev = lastValidLocation {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt >= 0.5 && dt <= 3.5 {
                let d = loc.distance(from: prev)
                // Ignore GPS drift jitter smaller than accuracy floor
                if d > max(3.5, acc * 0.45) {
                    rawSpeedMs = d / dt
                } else {
                    rawSpeedMs = 0
                }
            } else {
                rawSpeedMs = 0
            }
        }
        lastValidLocation = loc

        if rawSpeedMs < 0 { rawSpeedMs = 0 }
        let kmhRaw = rawSpeedMs * 3.6
        if kmhRaw < 2.5 {
            smoothSpeedMs = 0
        } else if smoothSpeedMs < 0.5 {
            smoothSpeedMs = rawSpeedMs
        } else {
            smoothSpeedMs = smoothSpeedMs * 0.45 + rawSpeedMs * 0.55
        }

        let finalKmh = Int((smoothSpeedMs * 3.6).rounded())
        let course = (loc.course >= 0 && smoothSpeedMs >= 1.2) ? loc.course : lastHeadingDeg

        TelemetryStore.shared.update { snap in
            snap.speedKmh = finalKmh
            snap.currentLocation = loc
            snap.courseDeg = course
            snap.accuracyM = acc
            snap.hasValidGpsFix = true
            snap.gpsDetail = "GPS ±\(Int(acc.rounded()))m"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        TelemetryStore.shared.update { $0.gpsDetail = "Đang tìm lại GPS…" }
    }
}
