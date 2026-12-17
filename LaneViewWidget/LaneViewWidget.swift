import ActivityKit
import WidgetKit
import SwiftUI
import UIKit

private let hudMint = Color(red: 0.65, green: 0.92, blue: 0.82)
private let hudSurface = Color(red: 0.055, green: 0.08, blue: 0.10)
private let hudURL = URL(string: "laneview://hud")!

private struct HUDReading {
    let context: ActivityViewContext<LaneActivity>
    var speed: Int? { context.isStale ? nil : context.state.currentSpeed(at: Date()) }
    var distance: Int? { context.isStale ? nil : context.state.currentDistance(at: Date()) }
    var danger: Bool { distance != nil && context.state.caution }
    var gpsLabel: String {
        if speed != nil { return "Tốc độ GPS" }
        if context.isStale { return "Chờ GPS" }
        return context.state.statusNote ?? "Chờ GPS"
    }
    var compactGpsLabel: String {
        if speed != nil { return "GPS" }
        return "Chờ GPS"
    }
}

private struct SmallHUD: View {
    let reading: HUDReading
    var showGpsStatus: Bool = true
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(reading.speed.map { String($0) } ?? "—")
                        .font(.system(size: 36, weight: .semibold)).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("km/h").font(.caption2).foregroundStyle(.secondary)
                }
                if showGpsStatus {
                    Text(reading.gpsLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 1)
            VStack(alignment: .trailing, spacing: 4) {
                Image(systemName: "car.rear.fill")
                    .font(.caption)
                    .foregroundStyle(reading.distance == nil ? Color.secondary : hudMint)
                Text(reading.distance.map { "\($0) m" } ?? "—")
                    .font(.headline).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                    .foregroundStyle(reading.danger ? Color.orange : (reading.distance == nil ? Color.secondary : Color.primary))
                Text(reading.distance == nil ? "Chưa đo" : "Ước tính")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }.padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
    }
}

private struct HUDActivityBody: View {
    @Environment(\.activityFamily) private var family
    let reading: HUDReading
    var body: some View {
        if family == .small {
            SmallHUD(reading: reading, showGpsStatus: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("LaneView", systemImage: "speedometer").font(.caption.weight(.semibold))
                    Spacer()
                    Text(reading.gpsLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }.foregroundStyle(hudMint)
                SmallHUD(reading: reading, showGpsStatus: false)
                if reading.danger {
                    Text("Nên tăng khoảng cách").font(.caption.weight(.medium)).foregroundStyle(.orange)
                }
            }.padding(14)
        }
    }
}

struct LaneLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaneActivity.self) { context in
            HUDActivityBody(reading: HUDReading(context: context))
                .activityBackgroundTint(nil)
                .activitySystemActionForegroundColor(hudMint)
                .widgetURL(hudURL)
        } dynamicIsland: { context in
            let r = HUDReading(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("LaneView", systemImage: "speedometer")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hudMint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(r.compactGpsLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.center) {
                    SmallHUD(reading: r, showGpsStatus: false).padding(.horizontal, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if r.danger {
                        Text("Nên tăng khoảng cách")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
            } compactLeading: {
                Image(systemName: "speedometer").foregroundStyle(hudMint)
            } compactTrailing: {
                Text(r.speed.map { "\($0)" } ?? "—").font(.caption.weight(.semibold)).monospacedDigit()
                    .accessibilityLabel(r.speed.map { "\($0) kilomet mỗi giờ" } ?? "Chờ GPS")
            } minimal: {
                Image(systemName: "speedometer").foregroundStyle(hudMint)
            }.widgetURL(hudURL)
        }.supplementalActivityFamilies([.small])
    }
}

// A widget is a launcher, not a second-by-second speedometer.
// No shared App Group entitlement or stored, potentially stale driving numbers.
struct LaneEntry: TimelineEntry { let date: Date }
struct LaneProvider: TimelineProvider {
    func placeholder(in context: Context) -> LaneEntry { LaneEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (LaneEntry) -> Void) { completion(LaneEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LaneEntry>) -> Void) {
        completion(Timeline(entries: [LaneEntry(date: Date())], policy: .never))
    }
}

private struct HUDShortcut: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var onDarkCard: Bool {
        showsBackground && renderingMode == .fullColor && family != .accessoryRectangular
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 3) {
                    Label("LaneView", systemImage: "speedometer").font(.headline).widgetAccentable()
                    Text("Mở HUD").font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
            case .systemMedium:
                HStack(spacing: 16) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 46, weight: .light))
                        .foregroundStyle(hudMint)
                        .widgetAccentable()
                    VStack(alignment: .leading, spacing: 5) {
                        Text("LaneView")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(onDarkCard ? Color.white : Color.primary)
                        Text("Mở HUD · Tốc độ GPS")
                            .font(.subheadline)
                            .foregroundStyle(onDarkCard ? Color.white.opacity(0.68) : Color.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(onDarkCard ? Color.white.opacity(0.60) : Color.secondary)
                }
            default:
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 31, weight: .medium))
                        .foregroundStyle(hudMint)
                        .widgetAccentable()
                    Spacer(minLength: 0)
                    Text("LaneView")
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(onDarkCard ? Color.white : Color.primary)
                    Text("Mở HUD")
                        .font(.subheadline).lineLimit(1)
                        .foregroundStyle(onDarkCard ? Color.white.opacity(0.68) : Color.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }.widgetURL(hudURL)
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular {
                    Color.clear
                } else {
                    hudSurface
                }
            }
    }
}

struct LaneStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LaneViewStatus", provider: LaneProvider()) { _ in HUDShortcut() }
            .configurationDisplayName("LaneView HUD")
            .description("Mở nhanh HUD khi xe đỗ. Tốc độ trực tiếp hiển thị trong Live Activity.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main struct LaneWidgets: WidgetBundle {
    var body: some Widget { LaneStatusWidget(); LaneLiveWidget() }
}
