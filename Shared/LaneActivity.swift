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

        static func gps(_ speed: Int?, captured: Date?, statusNote: String? = nil) -> Self {
            Self(speed: speed, caution: false, source: "GPS", speedCaptured: captured, statusNote: statusNote)
        }
        var expiry: Date {
            let dates = [
                distance == nil ? nil : captured?.addingTimeInterval(HUDPolicy.rangeLifetime),
                speed == nil ? nil : speedCaptured?.addingTimeInterval(HUDPolicy.speedLifetime)
            ].compactMap { $0 }
            return dates.min() ?? Date()
        }
        func currentSpeed(at now: Date) -> Int? {
            HUDPolicy.fresh(speedCaptured, now: now, limit: HUDPolicy.speedLifetime) ? speed : nil
        }
        func currentDistance(at now: Date) -> Int? {
            HUDPolicy.fresh(captured, now: now, limit: HUDPolicy.rangeLifetime) ? distance : nil
        }
    }
    var name: String
}
