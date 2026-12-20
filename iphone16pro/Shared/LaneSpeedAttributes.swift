import Foundation
import ActivityKit

public enum SafeDistanceCalc {
    public static func minSafeDistanceM(for speedKmh: Int?) -> Int? {
        guard let v = speedKmh, v > 0 else { return nil }
        if v < 60 { return max(10, Int((Double(v) * 0.55).rounded())) }
        if v == 60 { return 35 }
        if v <= 80 { return 55 }
        if v <= 100 { return 70 }
        return 100
    }
}

public struct LaneSpeedAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var speedKmh: Int?
        public var minSafeDistanceM: Int?

        public init(speedKmh: Int?, minSafeDistanceM: Int?) {
            self.speedKmh = speedKmh
            self.minSafeDistanceM = minSafeDistanceM
        }
    }

    public init() {}
}
