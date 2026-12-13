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
    }
    var name: String
}
