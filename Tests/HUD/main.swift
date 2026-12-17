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

// Definite-length DER CMS fixture.
let derEncap = derTLV(0x30, derTLV(0x06, oidData) + derTLV(0xa0, derTLV(0x04, plistBytes)))
let derSigned = derTLV(0x30, derTLV(0x02, [0x01]) + derTLV(0x31, []) + derEncap + derTLV(0x31, []))
let derCMS = Data(derTLV(0x30, derTLV(0x06, oidSignedData) + derTLV(0xa0, derSigned)))
check(SigningExpiry.expiration(in: derCMS).map { abs($0.timeIntervalSince(sampleExpiry)) < 1 } ?? false, "SigningExpiry parses definite-length DER CMS")

// Indefinite-length BER CMS fixture with constructed OCTET STRING split into 2 chunks.
let split = plistBytes.count / 2
let chunkedOctets = berIndef(0x24, derTLV(0x04, Array(plistBytes[..<split])) + derTLV(0x04, Array(plistBytes[split...])))
let berEncap = berIndef(0x30, derTLV(0x06, oidData) + berIndef(0xa0, chunkedOctets))
let berSigned = berIndef(0x30, derTLV(0x02, [0x01]) + derTLV(0x31, []) + berEncap + derTLV(0x31, []))
let berCMS = Data(berIndef(0x30, derTLV(0x06, oidSignedData) + berIndef(0xa0, berSigned)))
check(SigningExpiry.expiration(in: berCMS).map { abs($0.timeIntervalSince(sampleExpiry)) < 1 } ?? false, "SigningExpiry parses indefinite-length BER CMS")

// Malformed & edge cases fail closed.
check(SigningExpiry.expiration(in: Data()) == nil, "SigningExpiry rejects empty data")
check(SigningExpiry.expiration(in: Data(derCMS.dropLast())) == nil, "SigningExpiry rejects truncated CMS")
check(SigningExpiry.expiration(in: Data(derCMS + Data([0x00]))) == nil, "SigningExpiry rejects trailing garbage")
check(SigningExpiry.remaining(until: t, now: t.addingTimeInterval(1)) == "Đã hết hạn", "SigningExpiry expired label")
check(SigningExpiry.shouldRenew(until: t.addingTimeInterval(48 * 3600), now: t), "SigningExpiry 48h urgent threshold")
check(!SigningExpiry.shouldRenew(until: t.addingTimeInterval(48 * 3600 + 60), now: t), "SigningExpiry >48h non-urgent")
