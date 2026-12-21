import WidgetKit
import SwiftUI
import ActivityKit

@main
struct LaneViewLiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        LaneSpeedLiveActivity()
    }
}

struct LaneSpeedLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaneSpeedAttributes.self) { context in
            // Lock Screen / StandBy Live Activity Banner (Speed + Min Safe Distance, zero logo)
            HStack(spacing: 0) {
                VStack(spacing: 2) {
                    Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(context.state.isOverspeed ? Color(red: 0.94, green: 0.27, blue: 0.27) : .white)
                    Text("km/h")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity)

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 1, height: 48)

                VStack(spacing: 4) {
                    Text("Khoảng cách tối thiểu")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                    Text(context.state.minSafeDistanceM.map { "\($0) m" } ?? "—")
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .activityBackgroundTint(Color(red: 0.04, green: 0.05, blue: 0.08))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(context.state.isOverspeed ? Color(red: 0.94, green: 0.27, blue: 0.27) : .white)
                        Text("km/h")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Tối thiểu")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                        Text(context.state.minSafeDistanceM.map { "\($0) m" } ?? "—")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
                    }
                    .padding(.trailing, 6)
                }
            } compactLeading: {
                Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(context.state.isOverspeed ? Color(red: 0.94, green: 0.27, blue: 0.27) : .white)
            } compactTrailing: {
                Text(context.state.minSafeDistanceM.map { "\($0)m" } ?? "—")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
            } minimal: {
                Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(context.state.isOverspeed ? Color(red: 0.94, green: 0.27, blue: 0.27) : .white)
            }
        }
    }
}
