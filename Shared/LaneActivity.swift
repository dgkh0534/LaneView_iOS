import ActivityKit
import Foundation

struct LaneActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var distance: Int?
        var margin: Int?
        var speed: Int?
        var reference: Int?
        var caution: Bool
        var source: String
        var captured: Date?
        var speedCaptured: Date? = nil
        var statusNote: String? = nil
        var laneActive: Bool = false
        var leadPresent: Bool = false
        var calibProgress: Int? = nil

        static func gps(_ speed: Int?, captured: Date?, statusNote: String? = nil) -> Self {
            Self(
                speed: speed,
                caution: false,
                source: "GPS",
                speedCaptured: captured,
                statusNote: statusNote,
                laneActive: false,
                leadPresent: false,
                calibProgress: nil
            )
        }
        var expiry: Date? {
            let hasVisualRange = distance != nil || laneActive || leadPresent
            let dates = [
                hasVisualRange ? captured?.addingTimeInterval(HUDPolicy.rangeLifetime) : nil,
                speed == nil ? nil : speedCaptured?.addingTimeInterval(HUDPolicy.speedLifetime)
            ].compactMap { $0 }
            return dates.min()
        }
        func currentSpeed(at now: Date) -> Int? {
            HUDPolicy.fresh(speedCaptured, now: now, limit: HUDPolicy.speedLifetime) ? speed : nil
        }
        func currentDistance(at now: Date) -> Int? {
            HUDPolicy.fresh(captured, now: now, limit: HUDPolicy.rangeLifetime) ? distance : nil
        }
        func currentLaneActive(at now: Date) -> Bool {
            laneActive && HUDPolicy.fresh(captured, now: now, limit: HUDPolicy.rangeLifetime)
        }
        func currentLeadPresent(at now: Date) -> Bool {
            (leadPresent || distance != nil) && HUDPolicy.fresh(captured, now: now, limit: HUDPolicy.rangeLifetime)
        }
    }
    var name: String
}
