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
    private var lastHeadingPublishTime: Date = .distantPast
    private var lastGeocodeTime: Date = .distantPast
    private var lastGeocodeLocation: CLLocation?
    private var wasOverspeedInLastTick = false
    private var prevSmoothSpeedMs: Double = 0
    private var prevSpeedTimestamp: Date? = nil
    private var smoothedAccelMps2: Double = 0
    private var egoBrakeHoldUntil: Date = .distantPast
    private var brakeReleaseWorkItem: DispatchWorkItem?
    private var lastSnappedCoord: CLLocationCoordinate2D? = nil

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = 2.0
        manager.headingFilter = 8.0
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
            // Avoid calling requestLocation() while continuous updates already have a recent fix
            if lastValidLocation == nil {
                manager.requestLocation()
            }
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
        guard deg >= 0 else { return }

        // Throttle heading notifications so we NEVER spam the main thread or cause map touch stutter
        let now = Date()
        var delta = abs(deg - lastHeadingDeg)
        if delta > 180 { delta = 360 - delta }
        if delta < 6.0 || now.timeIntervalSince(lastHeadingPublishTime) < 0.45 {
            return
        }
        lastHeadingDeg = deg
        lastHeadingPublishTime = now
        if smoothSpeedMs < 1.2 {
            TelemetryStore.shared.update { snap in
                snap.courseDeg = deg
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

        let prevLoc = lastValidLocation
        var rawSpeedMs = loc.speed
        if rawSpeedMs < 0, let prev = prevLoc {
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
            smoothSpeedMs = smoothSpeedMs * 0.40 + rawSpeedMs * 0.60
        }

        let finalKmh = Int((smoothSpeedMs * 3.6).rounded())
        let course = (loc.course >= 0 && smoothSpeedMs >= 1.2) ? loc.course : lastHeadingDeg

        // Real GPS longitudinal acceleration & braking detection (with hysteresis + auto-release when parked)
        let now = Date()
        if let prevTs = prevSpeedTimestamp {
            let dt = loc.timestamp.timeIntervalSince(prevTs)
            if dt >= 0.25 && dt <= 3.5 {
                let rawAccel = max(-10.0, min(8.0, (smoothSpeedMs - prevSmoothSpeedMs) / dt))
                smoothedAccelMps2 = smoothedAccelMps2 * 0.45 + rawAccel * 0.55
                if (smoothedAccelMps2 <= -1.15 && prevSmoothSpeedMs >= 2.2) || (finalKmh == 0 && prevSmoothSpeedMs >= 2.2) {
                    egoBrakeHoldUntil = now.addingTimeInterval(finalKmh == 0 ? 1.8 : 1.15)
                } else if smoothedAccelMps2 >= 0.45 {
                    egoBrakeHoldUntil = .distantPast
                }
            } else if dt > 3.5 {
                smoothedAccelMps2 = 0
            }
        }
        prevSmoothSpeedMs = smoothSpeedMs
        prevSpeedTimestamp = loc.timestamp
        let isBrakingNow = (now < egoBrakeHoldUntil)
        let isHardBrakingNow = isBrakingNow && (smoothedAccelMps2 <= -2.55)
        let accelNow = smoothedAccelMps2

        // Ensure brake lights ALWAYS release when the vehicle stops and didUpdateLocations pauses
        brakeReleaseWorkItem?.cancel()
        brakeReleaseWorkItem = nil
        if isBrakingNow {
            let releaseDelay = max(0.35, egoBrakeHoldUntil.timeIntervalSince(now) + 0.12)
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, Date() >= self.egoBrakeHoldUntil else { return }
                self.smoothedAccelMps2 = 0
                TelemetryStore.shared.update { snap in
                    snap.egoBrakingActive = false
                    snap.egoHardBraking = false
                    snap.egoAccelerationMps2 = 0
                }
            }
            brakeReleaseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + releaseDelay, execute: work)
        }

        // Accumulate live trip distance & moving duration (reject GPS teleport jumps)
        var deltaDistM = 0.0
        var deltaMovingSec = 0.0
        if let prev = prevLoc {
            let dt = loc.timestamp.timeIntervalSince(prev.timestamp)
            if dt > 0.1 && dt <= 10.0 {
                let segM = loc.distance(from: prev)
                // Valid driving movement: > 1.5m and realistic speed <= 55 m/s (~200 km/h)
                if finalKmh >= 4 && segM >= 1.5 && segM <= dt * 55.0 {
                    deltaDistM = segM
                    deltaMovingSec = dt
                }
            }
        }

        // Snap-to-Lane: lock GPS smoothly onto nearest precomputed lane centerline (radius <= 2.5m, heading < 25 deg)
        var snappedCoordOut: CLLocationCoordinate2D? = nil
        var snappedLaneIdxOut: Int? = nil
        var snappedPermsOut: [String] = []
        if finalKmh >= 4 && acc <= 18.0 && course >= 0 {
            if let snapHit = LaneTileCacheManager.shared.snapToNearestLane(
                coordinate: loc.coordinate,
                courseDeg: course,
                maxRadiusM: 2.5,
                maxHeadingDeltaDeg: 25.0
            ) {
                let blendedCoord: CLLocationCoordinate2D
                if let prev = lastSnappedCoord {
                    let jumpM = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                        .distance(from: CLLocation(latitude: snapHit.snappedCoordinate.latitude, longitude: snapHit.snappedCoordinate.longitude))
                    if jumpM <= 18.0 {
                        blendedCoord = CLLocationCoordinate2D(
                            latitude: prev.latitude * 0.35 + snapHit.snappedCoordinate.latitude * 0.65,
                            longitude: prev.longitude * 0.35 + snapHit.snappedCoordinate.longitude * 0.65
                        )
                    } else {
                        blendedCoord = snapHit.snappedCoordinate
                    }
                } else {
                    blendedCoord = snapHit.snappedCoordinate
                }
                lastSnappedCoord = blendedCoord
                snappedCoordOut = blendedCoord
                snappedLaneIdxOut = snapHit.laneIndex
                snappedPermsOut = snapHit.turnPermissions
            } else {
                lastSnappedCoord = nil
            }
        } else if finalKmh < 2 {
            snappedCoordOut = lastSnappedCoord
        }

        TelemetryStore.shared.update { snap in
            snap.speedKmh = finalKmh
            snap.currentLocation = loc
            snap.courseDeg = course
            snap.accuracyM = acc
            snap.hasValidGpsFix = true
            snap.gpsDetail = "GPS ±\(Int(acc.rounded()))m"
            snap.egoAccelerationMps2 = accelNow
            snap.egoBrakingActive = isBrakingNow
            snap.egoHardBraking = isHardBrakingNow
            snap.snappedCoordinate = snappedCoordOut
            snap.snappedLaneIndex = snappedLaneIdxOut
            if !snappedPermsOut.isEmpty {
                snap.snappedTurnPermissions = snappedPermsOut
            }

            if deltaDistM > 0 {
                snap.tripDistanceMeters += deltaDistM
                snap.tripMovingSeconds += deltaMovingSec
            }
            if finalKmh > snap.tripMaxSpeedKmh {
                snap.tripMaxSpeedKmh = finalKmh
            }
            let isOver = finalKmh > snap.speedLimitKmh + 3 && finalKmh > 0
            if isOver && !self.wasOverspeedInLastTick {
                snap.tripOverspeedCount += 1
            }
            self.wasOverspeedInLastTick = isOver
        }

        OsmRoadDataEngine.shared.updateIfNeeded(for: loc)
        detectRoadAndLanesIfNeeded(for: loc, speedKmh: finalKmh)
    }

    private func detectRoadAndLanesIfNeeded(for loc: CLLocation, speedKmh: Int) {
        let now = Date()
        if now.timeIntervalSince(lastGeocodeTime) < 8.0 {
            if let prev = lastGeocodeLocation, loc.distance(from: prev) < 60 {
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

            // 1. Expressways (4 lanes, 100 km/h)
            if lower.contains("cao tốc") || lower.contains("expressway") || lower.contains("ct0") {
                lanes = 4
                limit = 100
            // 2. Major highways / boulevards / overpasses (4 lanes, 80 km/h)
            } else if lower.contains("xa lộ") || lower.contains("đại lộ") || lower.contains("quốc lộ")
                        || lower.contains("ql1") || lower.contains("ql52") || lower.contains("ql13")
                        || lower.contains("võ nguyên giáp") || lower.contains("vo nguyen giap")
                        || lower.contains("phạm văn đồng") || lower.contains("pham van dong")
                        || lower.contains("mai chí thọ") || lower.contains("mai chi tho")
                        || lower.contains("nguyễn văn linh") || lower.contains("nguyen van linh")
                        || lower.contains("overpass") || lower.contains("highway") || lower.contains("boulevard") {
                lanes = 4
                limit = 80
            // 3. Alleys, numbered streets, residential side streets (2 lanes, 50 km/h)
            } else if lower.contains("hẻm") || lower.contains("hem ") || lower.contains("alley")
                        || lower.contains("ngõ") || lower.contains("kiệt")
                        || lower.contains("đường số") || lower.contains("duong so")
                        || lower.contains("street no") || lower.contains("st. no")
                        || lower.contains("lane ") || lower.contains("group ") {
                lanes = 2
                limit = 50
            // 4. Major urban arterial roads (3 lanes, 60 km/h)
            } else if lower.contains("võ văn ngân") || lower.contains("vo van ngan")
                        || lower.contains("kha vạn cân") || lower.contains("kha van can")
                        || lower.contains("tô vĩnh diện") || lower.contains("to vinh dien")
                        || lower.contains("lê văn việt") || lower.contains("le van viet")
                        || lower.contains("hoàng diệu") || lower.contains("hoang dieu")
                        || lower.contains("đặng văn bi") || lower.contains("dang van bi")
                        || lower.contains("điện biên phủ") || lower.contains("dien bien phu")
                        || speedKmh >= 55 {
                lanes = 3
                limit = 60
            // 5. Default inner-city street (2 lanes, 50 km/h in residential zones)
            } else {
                lanes = 2
                limit = 50
            }

            TelemetryStore.shared.update { snap in
                if !snap.osmDataReady {
                    snap.currentRoadName = road
                    snap.autoLaneCount = lanes
                }
                let recentSign = snap.speedLimitFromSign && (snap.lastSignTime.map { Date().timeIntervalSince($0) < 60 } ?? false)
                if !recentSign && snap.speedLimitSource != "OSM" && snap.speedLimitSource != "Thủ công" {
                    snap.speedLimitKmh = limit
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clErr = error as? CLError, clErr.code == .locationUnknown,
           let last = lastValidLocation, abs(last.timestamp.timeIntervalSinceNow) < 15.0 {
            // Transient error while we still have a recent fix — don't overwrite status
            return
        }
        TelemetryStore.shared.update { $0.gpsDetail = "Đang tìm lại GPS…" }
    }
}
