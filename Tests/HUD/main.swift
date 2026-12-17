import Foundation

func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if !condition() { fatalError("FAIL: \(label)") }
    print("PASS: \(label)")
}

let t = Date(timeIntervalSince1970: 1000)

// 1. HUD GPS validity and expiry; real GPS and ActivityKit still need an iPhone.
check(HUDPolicy.speedKmh(0, accuracy: 0.5, horizontal: 4, captured: t, now: t) == 0, "HUD valid stationary speed")
check(HUDPolicy.speedKmh(17.3, accuracy: 0.7, horizontal: 4, captured: t, now: t) == 62, "HUD m/s to km/h")
check(HUDPolicy.speedKmh(-1, accuracy: 0.5, horizontal: 4, captured: t, now: t) == nil, "HUD unavailable speed")
check(HUDPolicy.speedKmh(.nan, accuracy: 0.5, horizontal: 4, captured: t, now: t) == nil, "HUD NaN rejected")
check(HUDPolicy.speedKmh(17, accuracy: 2, horizontal: 4, captured: t, now: t) == nil, "HUD low speed accuracy rejected")
check(HUDPolicy.speedKmh(17, accuracy: 0.4, horizontal: 26, captured: t, now: t) == nil, "HUD low location accuracy rejected")
check(HUDPolicy.speedKmh(17, accuracy: 0.4, horizontal: 4, captured: t, now: t.addingTimeInterval(2.5)) == nil, "HUD cached fix rejected")
check(HUDPolicy.fresh(t, now: t.addingTimeInterval(3.999), limit: HUDPolicy.speedLifetime), "HUD fresh GPS")
check(!HUDPolicy.fresh(t, now: t.addingTimeInterval(4), limit: HUDPolicy.speedLifetime), "HUD stale GPS hidden")
check(!HUDPolicy.fresh(t, now: t.addingTimeInterval(1.5), limit: HUDPolicy.rangeLifetime), "HUD stale range hidden")
check(!HUDPolicy.fresh(nil, now: t, limit: HUDPolicy.speedLifetime), "HUD missing fix hidden")

// 2. Live Activity adaptive update throttling.
check(HUDPolicy.activityMinInterval(hasDistance: true, thermalRaw: 0, lowPower: false) == 1.0, "ADAS Live Activity cadence avoids 1.5s stale flicker")
check(HUDPolicy.activityMinInterval(hasDistance: false, thermalRaw: 0, lowPower: false) == 1.5, "GPS-only normal Live Activity cadence")
check(HUDPolicy.activityMinInterval(hasDistance: false, thermalRaw: 2, lowPower: false) == 2.5, "Serious thermal relaxes GPS Live Activity cadence")
check(HUDPolicy.activityMinInterval(hasDistance: false, thermalRaw: 0, lowPower: true) == 2.5, "Low Power Mode relaxes GPS Live Activity cadence")
check(HUDPolicy.shouldPublishActivity(elapsed: 0.2, hasDistance: false, validityChanged: true, force: false), "Validity transitions publish immediately")
check(!HUDPolicy.shouldPublishActivity(elapsed: 1.0, hasDistance: false, validityChanged: false, force: false), "Routine GPS update throttled under 1.5s")
check(HUDPolicy.shouldPublishActivity(elapsed: 1.0, hasDistance: true, validityChanged: false, force: false), "ADAS update publishes at 1.0s")

// 3. Official Waze deep link, coordinate navigation, and fallback routing.
check(WazeLinks.preferredLaunchURL(canOpenApp: true) == WazeLinks.appScheme, "Waze installed uses waze:// scheme")
check(WazeLinks.preferredLaunchURL(canOpenApp: false) == WazeLinks.appStore, "Waze absent falls back to App Store")
check(WazeLinks.fallbackURL(after: WazeLinks.appScheme) == WazeLinks.universalLink, "waze:// failure falls back to Universal Link")
check(WazeLinks.fallbackURL(after: WazeLinks.appStore) == WazeLinks.universalLink, "App Store failure falls back to Universal Link")
check(WazeLinks.fallbackURL(after: WazeLinks.universalLink) == nil, "No infinite fallback loop after Universal Link")
let wazeNavApp = WazeLinks.navigationURL(latitude: 10.776889, longitude: 106.700806, canOpenApp: true)
check(wazeNavApp.absoluteString == "waze://?ll=10.776889,106.700806&navigate=yes", "Waze coordinate navigation uses waze:// with POSIX dot decimal")
let wazeNavWeb = WazeLinks.navigationURL(latitude: 10.776889, longitude: 106.700806, canOpenApp: false)
check(wazeNavWeb.absoluteString == "https://waze.com/ul?ll=10.776889,106.700806&navigate=yes", "Waze absent coordinate navigation uses https://waze.com/ul")
check(WazeLinks.fallbackURL(after: wazeNavApp)?.absoluteString == "https://waze.com/ul?ll=10.776889,106.700806&navigate=yes", "waze:// coordinate fallback preserves ll & navigate=yes")
check(WazeLinks.fallbackURL(after: wazeNavWeb) == nil, "No fallback loop after web navigation URL")
check(WazeLinks.navigationURL(latitude: .nan, longitude: 106.7, canOpenApp: true) == WazeLinks.appScheme, "Invalid NaN coordinate fails closed to plain launch URL")
check(WazeLinks.navigationURL(latitude: 95, longitude: 106.7, canOpenApp: false) == WazeLinks.appStore, "Out-of-range latitude fails closed to App Store")

// 4. SigningExpiry CMS DER and indefinite-length BER parsing + countdown rules.
func derLen(_ count: Int) -> [UInt8] {
    if count < 128 { return [UInt8(count)] }
    var n = count
    var bytes: [UInt8] = []
    while n > 0 { bytes.insert(UInt8(n & 0xff), at: 0); n >>= 8 }
    return [UInt8(0x80 | bytes.count)] + bytes
}
func derTLV(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag] + derLen(body.count) + body }
func berIndef(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag, 0x80] + body + [0x00, 0x00] }

let oidSignedData: [UInt8] = [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x02]
let oidData: [UInt8] = [0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x07,0x01]
let sampleExpiry = Date(timeIntervalSince1970: 1_800_000_000)
let samplePlist = try! PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": sampleExpiry, "Name": "LaneView"], format: .xml, options: 0)
let plistBytes = [UInt8](samplePlist)

let derEncap = derTLV(0x30, derTLV(0x06, oidData) + derTLV(0xa0, derTLV(0x04, plistBytes)))
let derSigned = derTLV(0x30, derTLV(0x02, [0x01]) + derTLV(0x31, []) + derEncap + derTLV(0x31, []))
let derCMS = Data(derTLV(0x30, derTLV(0x06, oidSignedData) + derTLV(0xa0, derSigned)))
check(SigningExpiry.expiration(in: derCMS).map { abs($0.timeIntervalSince(sampleExpiry)) < 1 } ?? false, "SigningExpiry parses definite-length DER CMS")

let split = plistBytes.count / 2
let chunkedOctets = berIndef(0x24, derTLV(0x04, Array(plistBytes[..<split])) + derTLV(0x04, Array(plistBytes[split...])))
let berEncap = berIndef(0x30, derTLV(0x06, oidData) + berIndef(0xa0, chunkedOctets))
let berSigned = berIndef(0x30, derTLV(0x02, [0x01]) + derTLV(0x31, []) + berEncap + derTLV(0x31, []))
let berCMS = Data(berIndef(0x30, derTLV(0x06, oidSignedData) + berIndef(0xa0, berSigned)))
check(SigningExpiry.expiration(in: berCMS).map { abs($0.timeIntervalSince(sampleExpiry)) < 1 } ?? false, "SigningExpiry parses indefinite-length BER CMS")

check(SigningExpiry.expiration(in: Data()) == nil, "SigningExpiry rejects empty data")
check(SigningExpiry.expiration(in: Data(derCMS.dropLast())) == nil, "SigningExpiry rejects truncated CMS")
check(SigningExpiry.expiration(in: Data(derCMS + Data([0x00]))) == nil, "SigningExpiry rejects trailing garbage")
check(SigningExpiry.remaining(until: t, now: t.addingTimeInterval(1)) == "Đã hết hạn", "SigningExpiry expired label")
check(SigningExpiry.remainingDays(until: t.addingTimeInterval(6 * 86400 + 23 * 3600), now: t) == "Còn 6 ngày", "SigningExpiry compact days omits hours/date")
check(SigningExpiry.shouldRenew(until: t.addingTimeInterval(48 * 3600), now: t), "SigningExpiry 48h urgent threshold")
check(!SigningExpiry.shouldRenew(until: t.addingTimeInterval(48 * 3600 + 60), now: t), "SigningExpiry >48h non-urgent")

// 5. ADASTracker: closest in-lane lead lock, anti-jitter smoothing, extended coast & lane stabilization.
func makeLane(offset: Double = 0, jitter: Double = 0) -> LanePair {
    var l: [Point] = [], r: [Point] = []
    for i in 0..<10 {
        let y = 0.45 + Double(i) * 0.05
        let halfW = 0.08 + (y - 0.45) * 0.55
        let bump = (i % 2 == 0 ? jitter : -jitter)
        l.append(Point(x: 0.50 + offset - halfW + bump, y: y))
        r.append(Point(x: 0.50 + offset + halfW - bump, y: y))
    }
    return LanePair(left: l, right: r)
}

var adas = ADASTracker()
let baseLane = makeLane(offset: 0, jitter: 0.008)
let farCar = Detection(x1: 0.48, y1: 0.36, x2: 0.52, y2: 0.41, score: 0.85)       // Too far/tiny -> ignored
let sideLaneCar = Detection(x1: 0.08, y1: 0.56, x2: 0.24, y2: 0.72, score: 0.90)  // Adjacent lane -> ignored
let midInLaneCar = Detection(x1: 0.44, y1: 0.46, x2: 0.56, y2: 0.57, score: 0.78) // Farther in-lane car
let closeLeadCar = Detection(x1: 0.41, y1: 0.58, x2: 0.59, y2: 0.76, score: 0.82) // Closest in-lane lead

let f1 = adas.process(boxes: [farCar, sideLaneCar, midInLaneCar, closeLeadCar], lanes: baseLane, at: t)
check(f1.boxes.count == 1, "ADASTracker outputs at most 1 locked lead vehicle")
check(f1.leadVehicle == closeLeadCar, "ADASTracker locks onto closest in-lane vehicle and ignores distant/side-lane cars")
check(!f1.leadCoasted && !f1.laneCoasted, "Fresh observation has coasted flags false")
check(f1.lanes != nil && (f1.lanes?.left.count ?? 0) == 12, "LaneStabilizer resamples clean 12-point ego lane")

// Micro-jitter within deadband holds steady without jumping.
let jitteredLead = Detection(x1: 0.413, y1: 0.582, x2: 0.593, y2: 0.762, score: 0.79)
let f2 = adas.process(boxes: [jitteredLead], lanes: makeLane(offset: 0, jitter: 0.015), at: t.addingTimeInterval(0.25))
check(f2.leadVehicle?.x1 == closeLeadCar.x1 && f2.leadVehicle?.y2 == closeLeadCar.y2, "Micro-deadband suppresses tiny YOLOP box jitter")

// Continuous coasting bridges missed AI frames (up to 2.0s / 6 frames for lead, 1.8s / 5 frames for lanes).
let f3 = adas.process(boxes: [], lanes: nil, at: t.addingTimeInterval(0.90))
check(f3.leadVehicle != nil && f3.leadCoasted, "Missed frame within 2.0s coasts lead vehicle with leadCoasted == true")
check(f3.lanes != nil && f3.laneCoasted, "Missed lane frame within 1.8s coasts smoothly with laneCoasted == true")

// Expired dropout (> 2.0s) releases both target and lane cleanly (never fabricates ghost car or fake lanes).
let f4 = adas.process(boxes: [], lanes: nil, at: t.addingTimeInterval(2.60))
check(f4.leadVehicle == nil && !f4.leadCoasted, "Expired dropout releases lead target cleanly")
check(f4.lanes == nil && !f4.laneCoasted, "Expired dropout clears lane cleanly without fabricating")

// Reject single-frame wild lane jump unless sustained across 2 frames.
adas.reset()
let steady = adas.process(boxes: [], lanes: makeLane(offset: 0), at: t)
let wildJump = adas.process(boxes: [], lanes: makeLane(offset: 0.22), at: t.addingTimeInterval(0.2))
check(wildJump.laneCoasted && abs((wildJump.lanes?.left.last?.x ?? 0) - (steady.lanes?.left.last?.x ?? 0)) < 0.01, "Single-frame wild lane jump is rejected and coasted")

// 6. DriveGear (P / N / D only — no R) & AmbientLighting time-of-day curve.
check(DriveGear.resolve(cameraActive: false, speedKmh: 65) == .park, "Camera off forces P regardless of speed")
check(DriveGear.resolve(cameraActive: false, speedKmh: nil) == .park, "Camera off with nil speed stays P")
check(DriveGear.resolve(cameraActive: true, speedKmh: nil) == .neutral, "Camera active with nil GPS shows N")
check(DriveGear.resolve(cameraActive: true, speedKmh: 0) == .neutral, "Camera active stopped (0 km/h) shows N")
check(DriveGear.resolve(cameraActive: true, speedKmh: 1) == .neutral, "Camera active creeping (1 km/h) stays N")
check(DriveGear.resolve(cameraActive: true, speedKmh: 2) == .drive, "Camera active moving (>= 2 km/h) switches to D")
check(DriveGear.resolve(cameraActive: true, speedKmh: 72) == .drive, "Highway GPS speed shows D")

check(AmbientLighting.nightFactor(minutesOfDay: 12 * 60) == 0.0, "Midday (12:00) nightFactor == 0.0")
check(AmbientLighting.nightFactor(minutesOfDay: 22 * 60) == 1.0, "Night (22:00) nightFactor == 1.0")
check(AmbientLighting.nightFactor(minutesOfDay: 2 * 60) == 1.0, "Pre-dawn (02:00) nightFactor == 1.0")
let duskVal = AmbientLighting.nightFactor(minutesOfDay: 17 * 60 + 45)
check(duskVal > 0.2 && duskVal < 0.8, "Dusk (17:45) transitions smoothly between day and night")
let dawnVal = AmbientLighting.nightFactor(minutesOfDay: 6 * 60 + 15)
check(dawnVal > 0.2 && dawnVal < 0.8, "Dawn (06:15) transitions smoothly between night and day")

// 7. GPSSpeedFilter: stationary 5 km/h indoor drift suppression + real driving responsiveness.
var gpsFilter = GPSSpeedFilter()
check(gpsFilter.update(speedMs: 1.40, speedAccuracy: 1.1, horizontalAccuracy: 15, courseAccuracy: 80, distanceFromAnchor: 1.2) == 0, "Stationary indoor 5 km/h drift stays 0 km/h")
check(gpsFilter.update(speedMs: 1.55, speedAccuracy: 0.5, horizontalAccuracy: 8, courseAccuracy: 20, distanceFromAnchor: 2.0) == 0, "Stationary drift within anchor radius stays 0 km/h")
check(gpsFilter.isStationary, "Filter remains locked stationary during indoor drift")
let drive1 = gpsFilter.update(speedMs: 2.4, speedAccuracy: 0.4, horizontalAccuracy: 5, courseAccuracy: 12, distanceFromAnchor: 5.5)
check(drive1 == 0 && gpsFilter.isStationary, "First gentle moving fix awaits second confirmation")
let drive2 = gpsFilter.update(speedMs: 2.6, speedAccuracy: 0.4, horizontalAccuracy: 5, courseAccuracy: 10, distanceFromAnchor: 8.1)
check(drive2 > 8.5 && !gpsFilter.isStationary, "Second clean moving fix unlocks smoothly")
let stopOut = gpsFilter.update(speedMs: 0.4, speedAccuracy: 0.4, horizontalAccuracy: 5, courseAccuracy: 25, distanceFromAnchor: nil)
check(stopOut == 0 && gpsFilter.isStationary, "Braking to standstill snaps cleanly back to 0 km/h")
let fastStart = gpsFilter.update(speedMs: 4.0, speedAccuracy: 0.5, horizontalAccuracy: 6, courseAccuracy: 8, distanceFromAnchor: 6.0)
check(fastStart > 14.0 && !gpsFilter.isStationary, "Brisk acceleration unlocks on first clean fix")
