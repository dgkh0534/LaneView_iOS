import ActivityKit
import WidgetKit
import SwiftUI
import UIKit

private let hudMint = Color(red: 0.56, green: 0.90, blue: 0.78)
private let hudIce = Color(red: 0.42, green: 0.82, blue: 1.0)
private let hudOrange = Color(red: 1.0, green: 0.62, blue: 0.04)
private let hudSurface = Color(red: 0.045, green: 0.055, blue: 0.075)
private let hudRoadTop = Color(red: 0.032, green: 0.047, blue: 0.078)
private let hudRoadBottom = Color(red: 0.071, green: 0.102, blue: 0.149)
private let hudHairline = Color.white.opacity(0.12)
private let hudURL = URL(string: "laneview://hud")!

/// Upright Honda SENSING 360 vector wordmark matching the main LaneView app header.
private struct WidgetWordmark: View {
    var height: CGFloat = 10
    var whiteColor: Color = .white

    var body: some View {
        let width = height * (306.0 / 26.0)
        Canvas { ctx, size in
            let sx = size.width / 306.0
            let sy = size.height / 26.0
            let strokeWidth = max(1.35, 4.3 * sy)
            let style = StrokeStyle(lineWidth: strokeWidth, lineCap: .square, lineJoin: .round)

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }

            var lane = Path()
            // L
            lane.move(to: pt(4, 4)); lane.addLine(to: pt(4, 19))
            lane.addQuadCurve(to: pt(8, 22), control: pt(4, 22))
            lane.addLine(to: pt(33, 22))
            // A
            lane.move(to: pt(43, 22)); lane.addLine(to: pt(49, 6.5))
            lane.addQuadCurve(to: pt(53.5, 4), control: pt(50, 4))
            lane.addLine(to: pt(66.5, 4))
            lane.addQuadCurve(to: pt(71, 6.5), control: pt(70, 4))
            lane.addLine(to: pt(77, 22))
            lane.move(to: pt(46.5, 15)); lane.addLine(to: pt(73.5, 15))
            // N
            lane.move(to: pt(88, 22)); lane.addLine(to: pt(88, 4.5))
            lane.addLine(to: pt(119, 21.5)); lane.addLine(to: pt(119, 4))
            // E
            lane.move(to: pt(160, 4)); lane.addLine(to: pt(134, 4))
            lane.addQuadCurve(to: pt(130.5, 7), control: pt(130.5, 4))
            lane.addLine(to: pt(130.5, 19))
            lane.addQuadCurve(to: pt(134, 22), control: pt(130.5, 22))
            lane.addLine(to: pt(160, 22))
            lane.move(to: pt(130.5, 13)); lane.addLine(to: pt(155, 13))

            var view = Path()
            // V
            view.move(to: pt(173, 4)); view.addLine(to: pt(187.5, 22))
            view.addLine(to: pt(191.5, 22)); view.addLine(to: pt(206, 4))
            // I
            view.move(to: pt(217, 4)); view.addLine(to: pt(217, 22))
            // E
            view.move(to: pt(258, 4)); view.addLine(to: pt(232, 4))
            view.addQuadCurve(to: pt(228.5, 7), control: pt(228.5, 4))
            view.addLine(to: pt(228.5, 19))
            view.addQuadCurve(to: pt(232, 22), control: pt(228.5, 22))
            view.addLine(to: pt(258, 22))
            view.move(to: pt(228.5, 13)); view.addLine(to: pt(253, 13))
            // W
            view.move(to: pt(268, 4)); view.addLine(to: pt(274, 22))
            view.addLine(to: pt(277.5, 22)); view.addLine(to: pt(285, 9))
            view.addLine(to: pt(292.5, 22)); view.addLine(to: pt(296, 22))
            view.addLine(to: pt(302, 4))

            ctx.stroke(lane, with: .color(whiteColor), style: style)
            ctx.stroke(view, with: .color(hudIce), style: style)
        }
        .frame(width: width, height: height)
        .accessibilityLabel("LaneView")
    }
}

private struct HUDReading {
    let context: ActivityViewContext<LaneActivity>
    let now: Date = Date()

    var speed: Int? { context.isStale ? nil : context.state.currentSpeed(at: now) }
    var distance: Int? { context.isStale ? nil : context.state.currentDistance(at: now) }
    var margin: Int? { distance == nil ? nil : context.state.margin }
    var reference: Int? { speed == nil ? nil : context.state.reference }
    var laneActive: Bool { !context.isStale && context.state.currentLaneActive(at: now) }
    var leadVisible: Bool { !context.isStale && context.state.currentLeadPresent(at: now) }
    var calibProgress: Int? { context.isStale ? nil : context.state.calibProgress }
    var danger: Bool {
        guard let d = distance else { return false }
        if context.state.caution { return true }
        if reference == nil, let spd = speed, spd >= 20, d < 14 { return true }
        return false
    }

    var safetyStatusText: String {
        if let pct = calibProgress, pct > 0, distance == nil {
            return "Tự hiệu chuẩn · \(pct)%"
        }
        if danger { return "Nên tăng khoảng cách" }
        if distance != nil { return "Khoảng cách an toàn" }
        if laneActive { return "Làn thông thoáng" }
        if let spd = speed {
            return spd == 0 ? "Xe đang đỗ" : "GPS trực tiếp"
        }
        return context.isStale ? "Chờ GPS" : (context.state.statusNote ?? "Chờ GPS")
    }

    var safetyProgress: Double {
        if let pct = calibProgress, pct > 0, distance == nil {
            return max(0.08, min(1.0, Double(pct) / 100.0))
        }
        if let d = distance {
            let target = Double(reference ?? 25)
            return max(0.12, min(1.0, Double(d) / max(10.0, target)))
        }
        if laneActive { return 1.0 }
        if let spd = speed {
            return max(0.05, min(1.0, Double(spd) / 120.0))
        }
        return 0.0
    }

    var minRefText: String? {
        if let ref = reference { return "Tối thiểu \(ref) m" }
        if let spd = speed, spd == 0 { return "Đang đỗ" }
        return nil
    }

    var footerLeftText: String? {
        if let m = margin, m > 0 { return "Dự phòng ±\(m) m" }
        if calibProgress != nil { return "Đang gom làn thẳng" }
        return nil
    }

    var clockText: String? {
        guard let ts = context.state.speedCaptured ?? context.state.captured else { return nil }
        return Self.timeFormatter.string(from: ts)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// Static-per-update Honda SENSING mini road view: perspective lanes, City RS 3D ego car,
/// dynamic lead car position & curved ACC radar waves (zero timers, zero thermal cost).
private struct CarPlayMiniRoad: View {
    let laneActive: Bool
    let leadVisible: Bool
    let distance: Int?
    let danger: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let cx = w * 0.5
            let horizonY = h * 0.12
            let topHalf = w * 0.15
            let botHalf = w * 0.42
            let egoW = min(w * 0.38, h * 0.46)
            let egoH = egoW * 1.12
            let egoY = h - egoH * 0.52
            let dNorm: CGFloat = {
                guard let d = distance else { return 0.42 }
                return CGFloat(min(1.0, max(0.0, Double(d - 8) / 52.0)))
            }()
            let leadW = egoW * (0.76 - dNorm * 0.28)
            let leadH = leadW * 1.12
            let leadY = horizonY + leadH * 0.52 + (1.0 - dNorm) * (h * 0.22)

            ZStack {
                LinearGradient(colors: [hudRoadTop, hudRoadBottom], startPoint: .top, endPoint: .bottom)

                // Ego lane corridor fill
                Path { p in
                    p.move(to: CGPoint(x: cx - topHalf, y: horizonY))
                    p.addLine(to: CGPoint(x: cx + topHalf, y: horizonY))
                    p.addLine(to: CGPoint(x: cx + botHalf, y: h))
                    p.addLine(to: CGPoint(x: cx - botHalf, y: h))
                    p.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [
                            Color.clear,
                            laneActive ? (danger ? hudOrange.opacity(0.14) : hudMint.opacity(0.12)) : Color.white.opacity(0.04)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                // Outer adjacent subtle guide lines
                Path { p in
                    p.move(to: CGPoint(x: cx - topHalf * 1.85, y: horizonY + 4))
                    p.addLine(to: CGPoint(x: cx - botHalf * 1.72, y: h))
                    p.move(to: CGPoint(x: cx + topHalf * 1.85, y: horizonY + 4))
                    p.addLine(to: CGPoint(x: cx + botHalf * 1.72, y: h))
                }
                .stroke(Color.white.opacity(0.13), style: StrokeStyle(lineWidth: 1, dash: [4, 6]))

                // Primary converging ego lane lines
                Path { p in
                    p.move(to: CGPoint(x: cx - topHalf, y: horizonY))
                    p.addLine(to: CGPoint(x: cx - botHalf, y: h))
                    p.move(to: CGPoint(x: cx + topHalf, y: horizonY))
                    p.addLine(to: CGPoint(x: cx + botHalf, y: h))
                }
                .stroke(
                    LinearGradient(
                        colors: laneActive ? [hudIce.opacity(0.25), Color.white.opacity(0.92)] : [Color.white.opacity(0.10), Color.white.opacity(0.35)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    style: laneActive
                        ? StrokeStyle(lineWidth: 2.0, lineCap: .round)
                        : StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [5, 5])
                )

                // Lead vehicle + curved ACC radar cone when a vehicle is detected ahead
                if leadVisible {
                    let accent = danger ? hudOrange : hudMint
                    let egoFrontY = egoY - egoH * 0.36
                    let leadRearY = leadY + leadH * 0.28

                    Path { p in
                        p.move(to: CGPoint(x: cx - egoW * 0.22, y: egoFrontY))
                        p.addLine(to: CGPoint(x: cx + egoW * 0.22, y: egoFrontY))
                        p.addLine(to: CGPoint(x: cx + leadW * 0.46, y: leadRearY))
                        p.addLine(to: CGPoint(x: cx - leadW * 0.46, y: leadRearY))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.24), accent.opacity(0.03)],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )

                    let span = max(8, egoFrontY - leadRearY)
                    ForEach(1..<4, id: \.self) { idx in
                        let t = CGFloat(idx) / 4.0
                        let ay = egoFrontY - span * t
                        let ar = egoW * (0.22 + t * 0.18)
                        Path { p in
                            p.addArc(
                                center: CGPoint(x: cx, y: ay + ar * 0.65),
                                radius: ar,
                                startAngle: .degrees(220),
                                endAngle: .degrees(320),
                                clockwise: false
                            )
                        }
                        .stroke(accent.opacity(danger ? 0.80 : 0.62), lineWidth: 1.2)
                    }

                    Ellipse()
                        .fill(Color.black.opacity(0.60))
                        .frame(width: leadW * 0.92, height: leadH * 0.24)
                        .blur(radius: 2)
                        .position(x: cx, y: leadY + leadH * 0.32)

                    Image("LeadSedan3D")
                        .resizable()
                        .scaledToFit()
                        .frame(width: leadW, height: leadH)
                        .position(x: cx, y: leadY)
                }

                // Ego Honda City RS 3D icon
                Ellipse()
                    .fill(Color.black.opacity(0.70))
                    .frame(width: egoW * 0.96, height: egoH * 0.24)
                    .blur(radius: 2.5)
                    .position(x: cx, y: egoY + egoH * 0.32)

                Image("CityRSEgo3D")
                    .resizable()
                    .scaledToFit()
                    .frame(width: egoW, height: egoH)
                    .position(x: cx, y: egoY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hudHairline, lineWidth: 1)
            }
        }
    }
}

/// Unified CarPlay Dashboard (.small) & Lock Screen Live Activity layout bounded strictly to real iOS/CarPlay heights.
private struct CarPlayHUDCard: View {
    let reading: HUDReading
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                compactCarPlayBody
            } else {
                lockScreenBody
            }
        }
        .accessibilityElement(children: .combine)
    }

    // CarPlay Dashboard (.small): strictly <= 90pt tall so header, telemetry, 3D road, and status bar never clip.
    private var compactCarPlayBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image("BrandIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 11, height: 11)
                            .clipShape(RoundedRectangle(cornerRadius: 2.5))
                        WidgetWordmark(height: 5.8)
                        Spacer(minLength: 0)
                    }

                    HStack(alignment: .lastTextBaseline, spacing: 3) {
                        Text(reading.speed.map { String($0) } ?? "—")
                            .font(.system(size: 23, weight: .semibold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                            .foregroundStyle(reading.speed == 0 ? Color.white.opacity(0.46) : Color.white)
                        Text("km/h")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                    }

                    Rectangle().fill(hudHairline).frame(height: 0.8)

                    HStack(spacing: 3) {
                        Image(systemName: "car.rear.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(reading.danger ? hudOrange : (reading.distance == nil ? Color.white.opacity(0.42) : hudMint))
                        Text("Xe trước")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.64))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        HStack(alignment: .lastTextBaseline, spacing: 1.5) {
                            Text(reading.distance.map { String($0) } ?? "—")
                                .font(.system(size: 14, weight: .semibold))
                                .monospacedDigit()
                                .minimumScaleFactor(0.75)
                                .lineLimit(1)
                                .foregroundStyle(reading.danger ? hudOrange : (reading.distance == nil ? Color.white.opacity(0.46) : Color.white))
                            if reading.distance != nil {
                                Text("m")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.55))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                CarPlayMiniRoad(
                    laneActive: reading.laneActive,
                    leadVisible: reading.leadVisible,
                    distance: reading.distance,
                    danger: reading.danger
                )
                .frame(width: 74, height: 58)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Text(reading.safetyStatusText)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(reading.danger ? hudOrange : (reading.distance != nil || reading.laneActive ? hudMint : Color.white.opacity(0.66)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 2)
                    if let refText = reading.minRefText {
                        Text(refText)
                            .font(.system(size: 9))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.56))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }

                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.14))
                        Capsule()
                            .fill(reading.danger ? hudOrange : hudMint)
                            .frame(width: max(3, bar.size.width * CGFloat(reading.safetyProgress)))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
    }

    // Lock Screen Live Activity: strictly <= 134pt tall so top LANEVIEW header & bottom safety bar are 100% visible.
    private var lockScreenBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image("BrandIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 15, height: 15)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5))
                WidgetWordmark(height: 8)
                Spacer(minLength: 4)
                if let clk = reading.clockText {
                    Text("GPS \(clk)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.48))
                        .lineLimit(1)
                }
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(reading.speed.map { String($0) } ?? "—")
                            .font(.system(size: 32, weight: .semibold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                            .foregroundStyle(reading.speed == 0 ? Color.white.opacity(0.46) : Color.white)
                        Text("km/h")
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.54))
                    }

                    Rectangle().fill(hudHairline).frame(height: 1)

                    HStack(alignment: .lastTextBaseline, spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "car.rear.fill")
                                .font(.caption2)
                                .foregroundStyle(reading.danger ? hudOrange : (reading.distance == nil ? Color.white.opacity(0.42) : hudMint))
                            Text("Xe phía trước")
                                .font(.caption2)
                                .foregroundStyle(Color.white.opacity(0.62))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 4)
                        HStack(alignment: .lastTextBaseline, spacing: 2) {
                            Text(reading.distance.map { String($0) } ?? "—")
                                .font(.system(size: 20, weight: .semibold))
                                .monospacedDigit()
                                .minimumScaleFactor(0.7)
                                .lineLimit(1)
                                .foregroundStyle(reading.danger ? hudOrange : (reading.distance == nil ? Color.white.opacity(0.44) : Color.white))
                            if reading.distance != nil {
                                Text("m")
                                    .font(.caption2)
                                    .foregroundStyle(Color.white.opacity(0.54))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                CarPlayMiniRoad(
                    laneActive: reading.laneActive,
                    leadVisible: reading.leadVisible,
                    distance: reading.distance,
                    danger: reading.danger
                )
                .frame(width: 106, height: 72)
            }

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 6) {
                    Text(reading.safetyStatusText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(reading.danger ? hudOrange : (reading.distance != nil || reading.laneActive ? hudMint : Color.white.opacity(0.66)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if let refText = reading.minRefText {
                        Text(refText)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.56))
                            .lineLimit(1)
                    } else if let left = reading.footerLeftText {
                        Text(left)
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }

                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(reading.danger ? hudOrange : hudMint)
                            .frame(width: max(3, bar.size.width * CGFloat(reading.safetyProgress)))
                    }
                }
                .frame(height: 3.5)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }
}

private struct HUDActivityBody: View {
    @Environment(\.activityFamily) private var family
    let reading: HUDReading

    var body: some View {
        CarPlayHUDCard(reading: reading, compact: family == .small)
    }
}

struct LaneLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LaneActivity.self) { context in
            HUDActivityBody(reading: HUDReading(context: context))
                .activityBackgroundTint(hudSurface)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(hudURL)
        } dynamicIsland: { context in
            let r = HUDReading(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image("BrandIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 15, height: 15)
                            .clipShape(RoundedRectangle(cornerRadius: 3.5))
                        WidgetWordmark(height: 8.5)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let refText = r.minRefText {
                        Text(refText)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    HStack(alignment: .center, spacing: 10) {
                        HStack(alignment: .lastTextBaseline, spacing: 3) {
                            Text(r.speed.map { String($0) } ?? "—")
                                .font(.system(size: 32, weight: .semibold))
                                .monospacedDigit()
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                            Text("km/h").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Xe phía trước").font(.caption2).foregroundStyle(.secondary)
                            Text(r.distance.map { "\($0) m" } ?? "—")
                                .font(.headline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(r.danger ? hudOrange : (r.distance == nil ? Color.secondary : Color.primary))
                        }
                    }
                    .padding(.horizontal, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        GeometryReader { bar in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.14))
                                Capsule()
                                    .fill(r.danger ? hudOrange : hudMint)
                                    .frame(width: max(3, bar.size.width * CGFloat(r.safetyProgress)))
                            }
                        }
                        .frame(height: 3.5)
                        Text(r.safetyStatusText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(r.danger ? hudOrange : Color.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: "speedometer")
                    .foregroundStyle(r.danger ? hudOrange : hudMint)
            } compactTrailing: {
                Text(r.speed.map { "\($0)" } ?? "—")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(r.danger ? hudOrange : Color.white)
                    .accessibilityLabel(r.speed.map { "\($0) kilomet mỗi giờ" } ?? "Chờ GPS")
            } minimal: {
                Image(systemName: "speedometer")
                    .foregroundStyle(r.danger ? hudOrange : hudMint)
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
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image("BrandIcon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        Spacer(minLength: 0)
                        WidgetWordmark(height: 9.5, whiteColor: onDarkCard ? Color.white : Color.primary)
                        Text("Mở nhanh HUD")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(onDarkCard ? Color.white.opacity(0.76) : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text("GPS · JASSO · ADAS")
                            .font(.caption2)
                            .foregroundStyle(onDarkCard ? Color.white.opacity(0.46) : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    CarPlayMiniRoad(laneActive: false, leadVisible: false, distance: nil, danger: false)
                        .frame(width: 106)
                }
            default:
                VStack(alignment: .leading, spacing: 8) {
                    Image("BrandIcon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Spacer(minLength: 0)
                    WidgetWordmark(height: 8.5, whiteColor: onDarkCard ? Color.white : Color.primary)
                    Text("Mở nhanh HUD")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(onDarkCard ? Color.white.opacity(0.72) : Color.secondary)
                    Text("GPS · JASSO · ADAS")
                        .font(.caption2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(onDarkCard ? Color.white.opacity(0.46) : Color.secondary)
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
            .description("Mở nhanh HUD trên CarPlay. Tốc độ, xe phía trước và làn đường trực tiếp hiển thị trong Live Activity.")
            .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

@main struct LaneWidgets: WidgetBundle {
    var body: some Widget { LaneStatusWidget(); LaneLiveWidget() }
}
