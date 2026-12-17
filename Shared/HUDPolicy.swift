import Foundation

/// Separate freshness windows, Live Activity throttling, and official Waze launch URLs.
/// No fabricated zero speed or fake distance.
enum HUDPolicy {
    static let speedLifetime: TimeInterval = 4
    static let rangeLifetime: TimeInterval = 1.5

    static func fresh(_ date: Date?, now: Date, limit: TimeInterval) -> Bool {
        guard let date = date else { return false }
        let age = now.timeIntervalSince(date)
        return age >= -0.25 && age < limit
    }

    static func speedKmh(_ speed: Double, accuracy: Double, horizontal: Double, captured: Date, now: Date) -> Int? {
        guard speed.isFinite, accuracy.isFinite, horizontal.isFinite,
              speed >= 0, speed <= 120, accuracy >= 0, accuracy <= 1.5,
              horizontal >= 0, horizontal <= 25,
              fresh(captured, now: now, limit: 2.5) else { return nil }
        return Int((speed * 3.6).rounded())
    }

    /// Minimum interval between routine Live Activity updates.
    /// Keeps ADAS range updates (< 1.5 s staleDate) from flickering while conserving battery/heat in GPS-only mode.
    static func activityMinInterval(hasDistance: Bool, thermalRaw: Int, lowPower: Bool) -> TimeInterval {
        if hasDistance { return 1.0 }
        if thermalRaw >= 2 || lowPower { return 2.5 }
        return 1.5
    }

    static func shouldPublishActivity(
        elapsed: TimeInterval,
        hasDistance: Bool,
        validityChanged: Bool,
        force: Bool,
        thermalRaw: Int = 0,
        lowPower: Bool = false
    ) -> Bool {
        if force || validityChanged { return true }
        guard elapsed.isFinite else { return false }
        return elapsed >= activityMinInterval(hasDistance: hasDistance, thermalRaw: thermalRaw, lowPower: lowPower)
    }
}

/// Official Waze deep link and fallback URLs (https://developers.google.com/waze/deeplinks).
enum WazeLinks {
    static let appScheme = URL(string: "waze://")!
    static let universalLink = URL(string: "https://waze.com/ul")!
    static let appStore = URL(string: "https://apps.apple.com/app/id323229106")!

    static func preferredLaunchURL(canOpenApp: Bool) -> URL {
        canOpenApp ? appScheme : appStore
    }

    static func navigationURL(latitude: Double, longitude: Double, canOpenApp: Bool) -> URL {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            return preferredLaunchURL(canOpenApp: canOpenApp)
        }
        let posix = Locale(identifier: "en_US_POSIX")
        let lat = String(format: "%.6f", locale: posix, latitude)
        let lon = String(format: "%.6f", locale: posix, longitude)
        let raw = canOpenApp
            ? "waze://?ll=\(lat),\(lon)&navigate=yes"
            : "https://waze.com/ul?ll=\(lat),\(lon)&navigate=yes"
        return URL(string: raw) ?? preferredLaunchURL(canOpenApp: canOpenApp)
    }

    static func fallbackURL(after attempted: URL) -> URL? {
        if attempted.scheme == "waze" {
            if let query = attempted.query, !query.isEmpty,
               let web = URL(string: "https://waze.com/ul?\(query)") {
                return web
            }
            return universalLink
        }
        if attempted == appStore {
            return universalLink
        }
        return nil
    }
}

/// Automotive-grade stationary drift suppression and adaptive EMA smoothing for GPS speed.
/// Eliminates phantom 2–6 km/h indoor/parked drift while preserving instant response when driving.
struct GPSSpeedFilter {
    private(set) var isStationary: Bool = true
    private var smoothedKmh: Double = 0
    private var movingConfirmCount: Int = 0
    private var slowConfirmCount: Int = 0

    mutating func reset() {
        isStationary = true
        smoothedKmh = 0
        movingConfirmCount = 0
        slowConfirmCount = 0
    }

    mutating func update(
        speedMs: Double,
        speedAccuracy: Double,
        horizontalAccuracy: Double,
        courseAccuracy: Double,
        distanceFromAnchor: Double?
    ) -> Double {
        guard speedMs.isFinite, speedAccuracy.isFinite, horizontalAccuracy.isFinite,
              speedMs >= 0 else {
            reset()
            return 0
        }

        // Hard GNSS noise floor (< 2.0 km/h always snaps cleanly to 0).
        if speedMs < 0.55 {
            isStationary = true
            smoothedKmh = 0
            movingConfirmCount = 0
            slowConfirmCount = 0
            return 0
        }

        let rawKmh = speedMs * 3.6
        let poorSignalToNoise = speedMs <= max(1.10, speedAccuracy * 1.45)
        let weakIndoorFix = speedMs < 2.20 && horizontalAccuracy > 12.0
        let wildCourse = speedMs < 1.95 && courseAccuracy >= 0 && courseAccuracy > 45.0
        let noRealDisplacement: Bool
        if let dist = distanceFromAnchor, dist.isFinite {
            let minMove = max(4.0, horizontalAccuracy * 0.55)
            noRealDisplacement = speedMs < 2.80 && dist < minMove
        } else {
            noRealDisplacement = false
        }

        if isStationary {
            let isLikelyDrift = (speedMs < 1.65 && poorSignalToNoise) || weakIndoorFix || wildCourse || noRealDisplacement
            if isLikelyDrift {
                movingConfirmCount = 0
                smoothedKmh = 0
                return 0
            }

            // Immediate unlock on unmistakable driving fix (>= 11.5 km/h, tight fix, real displacement).
            let strongDrive = speedMs >= 3.20 && speedAccuracy <= 1.0 && horizontalAccuracy <= 14.0 &&
                (distanceFromAnchor.map { $0 >= 3.0 } ?? true)
            if strongDrive {
                isStationary = false
                movingConfirmCount = 0
                slowConfirmCount = 0
                smoothedKmh = rawKmh
                return smoothedKmh
            }

            // Require 2 consecutive clean moving fixes before breaking stationary lock.
            movingConfirmCount += 1
            if movingConfirmCount >= 2 {
                isStationary = false
                movingConfirmCount = 0
                slowConfirmCount = 0
                smoothedKmh = rawKmh
                return smoothedKmh
            }
            smoothedKmh = 0
            return 0
        }

        // Currently driving: detect clean stop at traffic lights / parking.
        if speedMs < 0.65 {
            isStationary = true
            smoothedKmh = 0
            movingConfirmCount = 0
            slowConfirmCount = 0
            return 0
        }
        if speedMs < 1.15 && speedMs <= speedAccuracy * 1.25 {
            slowConfirmCount += 1
            if slowConfirmCount >= 2 {
                isStationary = true
                smoothedKmh = 0
                movingConfirmCount = 0
                slowConfirmCount = 0
                return 0
            }
        } else {
            slowConfirmCount = 0
        }

        // Responsive EMA smoothing: fast during acceleration/braking, calm during steady cruise.
        let delta = abs(rawKmh - smoothedKmh)
        let alpha = delta >= 4.0 ? 0.72 : 0.45
        smoothedKmh = smoothedKmh == 0 ? rawKmh : (smoothedKmh + alpha * (rawKmh - smoothedKmh))
        return smoothedKmh
    }
}
