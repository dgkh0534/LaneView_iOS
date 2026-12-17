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
