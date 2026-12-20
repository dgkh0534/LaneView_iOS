import Foundation
import CoreLocation

/// Urban anti-jitter GPS speed engine tuned for smooth iPhone 7 + CarPlay updates.
final class UrbanGpsEngine: NSObject, CLLocationManagerDelegate {
    static let shared = UrbanGpsEngine()

    private let manager = CLLocationManager()
    private var smoothedSpeedMs: Double? = nil
    private var lastFixDate: Date? = nil
    private var watchdogTimer: Timer? = nil
    private var started = false

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        if !started {
            started = true
            startWatchdog()
        }
        let status = currentAuthStatus()
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
            TelemetryStore.shared.update { $0.gpsDetail = "Đang xin quyền GPS…" }
        } else if status == .authorizedAlways || status == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
            TelemetryStore.shared.update { $0.gpsDetail = "Đang dò tín hiệu GPS…" }
        } else {
            TelemetryStore.shared.update {
                $0.speedKmh = nil
                $0.gpsDetail = "Chưa cấp quyền Vị trí"
            }
        }
    }

    func requestPermission() {
        manager.requestAlwaysAuthorization()
    }

    private func currentAuthStatus() -> CLAuthorizationStatus {
        return manager.authorizationStatus
    }

    private func startWatchdog() {
        DispatchQueue.main.async { [weak self] in
            self?.watchdogTimer?.invalidate()
            self?.watchdogTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                if let last = self.lastFixDate, Date().timeIntervalSince(last) > 6.0 {
                    self.smoothedSpeedMs = nil
                    TelemetryStore.shared.update {
                        $0.speedKmh = nil
                        $0.gpsDetail = "Mất tín hiệu GPS"
                    }
                }
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        start()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        if loc.horizontalAccuracy < 0 || loc.horizontalAccuracy > 45.0 {
            return
        }
        lastFixDate = Date()
        let rawSpeed = loc.speed >= 0 ? loc.speed : 0.0
        let cleanSpeed = rawSpeed < 0.8 ? 0.0 : rawSpeed
        let prev = smoothedSpeedMs ?? cleanSpeed
        let alpha = cleanSpeed == 0.0 ? 0.55 : 0.35
        let next = prev + (cleanSpeed - prev) * alpha
        smoothedSpeedMs = next
        let kmh = Int((next * 3.6).rounded())
        let acc = Int(loc.horizontalAccuracy.rounded())
        TelemetryStore.shared.update {
            $0.speedKmh = max(0, kmh)
            $0.gpsDetail = "GPS ±\(acc) m"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        TelemetryStore.shared.update {
            $0.gpsDetail = "Lỗi GPS"
        }
    }
}
