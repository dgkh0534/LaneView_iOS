import Foundation
import CoreLocation
import CoreMotion

final class UrbanGpsEngine: NSObject, CLLocationManagerDelegate {
    static let shared = UrbanGpsEngine()

    private let manager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private let imuQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "vn.laneview.gps.imu"
        q.maxConcurrentOperationCount = 1
        return q
    }()
    private let geocoder = CLGeocoder()
    private var started = false
    private var smoothSpeedMs: Double = 0
    private var lastValidLocation: CLLocation?
    private var lastHeadingDeg: Double = 0
    private var fusedCourseDeg: Double = 0
    private var hasFusedCourse: Bool = false
    private var lastImuSampleTime: TimeInterval? = nil
    private var imuGyroDeltaDeg: Double = 0
    private let imuLock = NSLock()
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
    private var lastSnappedRoadId: Int64? = nil

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = 1.5
        manager.headingFilter = 5.0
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
        startImuGyroDeadReckoningIfNeeded()
    }

    private func startImuGyroDeadReckoningIfNeeded() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 0.10 // 10 Hz low-power yaw dead-reckoning
        motionManager.startDeviceMotionUpdates(to: imuQueue) { [weak self] motion, _ in
            guard let self = self, let m = motion else { return }
            // Gravity-projected vertical yaw rate (negative around UP vector = clockwise compass turn!)
            let upYawRadPerSec = -(m.rotationRate.x * m.gravity.x + m.rotationRate.y * m.gravity.y + m.rotationRate.z * m.gravity.z)
            let yawDegPerSec = upYawRadPerSec * 180.0 / .pi
            self.imuLock.lock()
            if let prevT = self.lastImuSampleTime {
                let dt = m.timestamp - prevT
                if dt > 0.005 && dt < 0.5 && abs(yawDegPerSec) >= 1.8 {
                    self.imuGyroDeltaDeg += yawDegPerSec * dt
                }
            }
            self.lastImuSampleTime = m.timestamp
            self.imuLock.unlock()
        }
    }

    private static func blendAnglesDeg(_ a: Double, _ b: Double, weightB: Double) -> Double {
        let ra = a * .pi / 180.0
        let rb = b * .pi / 180.0
        let x = cos(ra) * (1.0 - weightB) + cos(rb) * weightB
        let y = sin(ra) * (1.0 - weightB) + sin(rb) * weightB
        let deg = atan2(y, x) * 180.0 / .pi
        return deg >= 0 ? deg : deg + 360.0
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

        // Sensor-Fused GPS Course + CoreMotion Gyroscope Yaw Dead-Reckoning (zero turn lag!)
        imuLock.lock()
        let gyroDelta = imuGyroDeltaDeg
        imuGyroDeltaDeg = 0
        imuLock.unlock()

        let rawCourse = (loc.course >= 0 && smoothSpeedMs >= 1.1) ? loc.course : lastHeadingDeg
        let course: Double
        if smoothSpeedMs >= 1.1 && loc.course >= 0 {
            if !hasFusedCourse {
                fusedCourseDeg = loc.course
                hasFusedCourse = true
            } else {
                let predicted = (fusedCourseDeg + gyroDelta).truncatingRemainder(dividingBy: 360.0)
                let normPred = predicted >= 0 ? predicted : predicted + 360.0
                let courseTrust = (loc.courseAccuracy >= 0 && loc.courseAccuracy <= 18.0) ? 0.68 : 0.52
                fusedCourseDeg = Self.blendAnglesDeg(normPred, loc.course, weightB: courseTrust)
            }
            course = fusedCourseDeg
        } else {
            course = rawCourse
        }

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

        // Snap-to-Lane: Multi-Tile Continuity-Locked GPS Centerline Lock + 0.20s Latency Compensation!
        var snappedCoordOut: CLLocationCoordinate2D? = nil
        var snappedLaneIdxOut: Int? = nil
        var snappedPermsOut: [String] = []
        if finalKmh >= 3 && acc <= 24.0 && course >= 0 {
            if let snapHit = LaneTileCacheManager.shared.snapToNearestLane(
                coordinate: loc.coordinate,
                courseDeg: course,
                maxRadiusM: 6.2,
                maxHeadingDeltaDeg: 32.0,
                preferredRoadId: lastSnappedRoadId
            ) {
                lastSnappedRoadId = snapHit.roadId
                // Compensate ~0.20s CoreLocation pipeline latency along the locked lane bearing
                let leadDistM = min(3.5, smoothSpeedMs * 0.20)
                let bRad = snapHit.laneBearingDeg * .pi / 180.0
                let cosLat = max(0.2, cos(snapHit.snappedCoordinate.latitude * .pi / 180.0))
                let compCoord = CLLocationCoordinate2D(
                    latitude: snapHit.snappedCoordinate.latitude + (cos(bRad) * leadDistM) / 111320.0,
                    longitude: snapHit.snappedCoordinate.longitude + (sin(bRad) * leadDistM) / (111320.0 * cosLat)
                )

                let blendedCoord: CLLocationCoordinate2D
                if let prev = lastSnappedCoord {
                    let jumpM = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                        .distance(from: CLLocation(latitude: compCoord.latitude, longitude: compCoord.longitude))
                    if jumpM <= 20.0 {
                        blendedCoord = CLLocationCoordinate2D(
                            latitude: prev.latitude * 0.28 + compCoord.latitude * 0.72,
                            longitude: prev.longitude * 0.28 + compCoord.longitude * 0.72
                        )
                    } else {
                        blendedCoord = compCoord
                    }
                } else {
                    blendedCoord = compCoord
                }
                lastSnappedCoord = blendedCoord
                snappedCoordOut = blendedCoord
                snappedLaneIdxOut = snapHit.laneIndex
                snappedPermsOut = snapHit.turnPermissions
            } else {
                lastSnappedCoord = nil
                lastSnappedRoadId = nil
            }
        } else if finalKmh < 3 {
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
