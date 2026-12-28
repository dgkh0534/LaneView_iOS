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
    private func speedColor(overspeed: Bool, critical: Bool) -> Color {
        if overspeed || critical {
            return Color(red: 0.94, green: 0.27, blue: 0.27)
        }
        return .white
    }

    private func qcvnBadges(state: LaneSpeedAttributes.ContentState, size: CGFloat) -> some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color(red: 0.86, green: 0.15, blue: 0.15), lineWidth: max(2.2, size * 0.105)))
                Text("\(state.speedLimitKmh)")
                    .font(.system(size: size * (state.speedLimitKmh >= 100 ? 0.34 : 0.40), weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.black)
            }
            .frame(width: size, height: size)

            if let minLim = state.minSpeedLimitKmh {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.11, green: 0.31, blue: 0.85))
                        .overlay(Circle().stroke(Color.white, lineWidth: max(1.6, size * 0.075)))
                    Text("\(minLim)")
                        .font(.system(size: size * (minLim >= 100 ? 0.34 : 0.40), weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                }
                .frame(width: size * 0.92, height: size * 0.92)
            }
        }
    }

    private func alertPill(banner: String, critical: Bool) -> some View {
        Text(banner)
            .font(.system(size: 11.5, weight: .bold, design: .rounded))
            .lineLimit(1)
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(
                    critical
                        ? Color(red: 0.86, green: 0.15, blue: 0.15)
                        : (banner.contains("Đèn đỏ") || banner.contains("phanh")
                            ? Color(red: 0.92, green: 0.35, blue: 0.05)
                            : Color(red: 0.05, green: 0.53, blue: 0.91))
                )
            )
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaneSpeedAttributes.self) { context in
            // Lock Screen / StandBy Live Activity Banner (Speed + QCVN Limits + Safe Distance + Live Alert)
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    VStack(spacing: 2) {
                        Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(speedColor(overspeed: context.state.isOverspeed, critical: context.state.isAlertCritical))
                        Text("km/h")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)

                    qcvnBadges(state: context.state, size: 36)

                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 1, height: 42)
                        .padding(.horizontal, 10)

                    VStack(spacing: 3) {
                        Text("Tối thiểu")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                        Text(context.state.minSafeDistanceM.map { "\($0) m" } ?? "—")
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
                    }
                    .frame(maxWidth: .infinity)
                }

                if let banner = context.state.alertBanner {
                    alertPill(banner: banner, critical: context.state.isAlertCritical)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .activityBackgroundTint(Color(red: 0.04, green: 0.05, blue: 0.08))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(speedColor(overspeed: context.state.isOverspeed, critical: context.state.isAlertCritical))
                        Text("km/h")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Tối thiểu")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.65))
                        Text(context.state.minSafeDistanceM.map { "\($0) m" } ?? "—")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
                    }
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        qcvnBadges(state: context.state, size: 28)
                        Spacer(minLength: 4)
                        if let banner = context.state.alertBanner {
                            alertPill(banner: banner, critical: context.state.isAlertCritical)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(speedColor(overspeed: context.state.isOverspeed, critical: context.state.isAlertCritical))
            } compactTrailing: {
                if let cam = context.state.nearbyCameraMeters, cam <= 300 {
                    HStack(spacing: 2) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("\(cam)m")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    .foregroundColor(Color(red: 0.98, green: 0.57, blue: 0.14))
                } else {
                    Text(context.state.minSafeDistanceM.map { "\($0)m" } ?? "—")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Color(red: 0.25, green: 0.88, blue: 0.53))
                }
            } minimal: {
                Text(context.state.speedKmh.map { "\($0)" } ?? "—")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(speedColor(overspeed: context.state.isOverspeed, critical: context.state.isAlertCritical))
            }
        }
    }
}
