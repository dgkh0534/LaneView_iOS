import Foundation
import CoreLocation

final class UrbanGpsEngine: NSObject, CLLocationManagerDelegate {
    static let shared = UrbanGpsEngine()

    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var started = false
    private var smoothSpeedMs: Double = 0
    private var lastValidLocation: CLLocation?
    private var lastHeadingDeg: Double = 0
    private var lastGeocodeTime: Date = .distantPast
    private var lastGeocodeLocation: CLLocation?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.headingFilter = 2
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
            if smoothSpeedMs < 1.2 {
                TelemetryStore.shared.update { snap in
                    snap.courseDeg = deg
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }

        let age = abs(loc.timestamp.timeIntervalSinceNow)
        if age > 8.0 { return }

        let acc = loc.horizontalAccuracy
        if acc < 0 || acc > 45 {
            TelemetryStore.shared.update {
                $0.gpsDetail = "GPS yếu (±\(Int(max(0, acc)))m)"
                $0.accuracyM = acc
            }
            return
        }

        var rawSpeedMs = loc.speed
        if rawSpeedMs < 0, let prev = lastValidLocation {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt >= 0.5 && dt <= 3.5 {
                let d = loc.distance(from: prev)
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
            smoothSpeedMs = smoothSpeedMs * 0.42 + rawSpeedMs * 0.58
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
            // Speed-assisted fallback if road name hasn't resolved yet
            if snap.currentRoadName.isEmpty {
                if finalKmh >= 75 {
                    snap.autoLaneCount = 4
                } else if finalKmh >= 40 {
                    snap.autoLaneCount = 3
                } else {
                    snap.autoLaneCount = 3
                }
            }
        }

        detectRoadAndLanesIfNeeded(for: loc, speedKmh: finalKmh)
    }

    private func detectRoadAndLanesIfNeeded(for loc: CLLocation, speedKmh: Int) {
        let now = Date()
        if now.timeIntervalSince(lastGeocodeTime) < 10.0 {
            if let prev = lastGeocodeLocation, loc.distance(from: prev) < 100 {
                return
            }
        }
        guard !geocoder.isGeocoding else { return }
        lastGeocodeTime = now
        lastGeocodeLocation = loc

        geocoder.reverseGeocodeLocation(loc) { placemarks, _ in
            guard let pm = placemarks?.first else { return }
            let road = (pm.thoroughfare ?? pm.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !road.isEmpty else { return }

            let lower = road.lowercased()
            let lanes: Int
            let limit: Int
            if lower.contains("cao tốc") || lower.contains("expressway") || lower.contains("ct") {
                lanes = 4
                limit = 100
            } else if lower.contains("xa lộ") || lower.contains("đại lộ") || lower.contains("quốc lộ")
                        || lower.contains("ql") || lower.contains("võ nguyên giáp")
                        || lower.contains("phạm văn đồng") || lower.contains("mai chí thọ")
                        || lower.contains("nguyễn văn linh") || lower.contains("overpass") {
                lanes = 4
                limit = 80
            } else if lower.contains("hẻm") || lower.contains("alley") || lower.contains("ngõ") || lower.contains("đường số") {
                lanes = 2
                limit = 50
            } else {
                lanes = speedKmh >= 70 ? 4 : 3
                limit = 60
            }

            TelemetryStore.shared.update { snap in
                snap.currentRoadName = road
                snap.autoLaneCount = lanes
                snap.speedLimitKmh = limit
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        TelemetryStore.shared.update { $0.gpsDetail = "Đang tìm lại GPS…" }
    }
}
