import SwiftUI
import Combine

// Smooth 60fps display-side interpolator for 3D Spatial Honda SENSING visualization.
// Interpolates visual coordinates between 2-3 Hz YOLOP updates so the 3D lead car,
// real adjacent-lane vehicles, and curved highway corridor glide continuously without stepping.
// Purely visual; calibrated metric distances always come directly from RangeProfile / KinematicRangeEngine.
final class RoadDisplayAnimator: ObservableObject {
    struct AnimatedSurrounding {
        let id: Int
        var centerX: Double
        var bottomY: Double
        var width: Double
        var side: SurroundingLaneSide
        var kind: SurroundingKind
        var inBlindSpot: Bool
        var alpha: Double
    }

    private var lastTick: Date?
    var radarPhase: Double = 0
    var bsmPhase: Double = 0
    var roadOffset: Double = 0
    var nightFactor: Double = AmbientLighting.nightFactor(for: Date())

    var leadVisible: Bool = false
    var leadAlpha: Double = 0
    var leadCenterX: Double = 0.5
    var leadBottomY: Double = 0.62
    var leadWidth: Double = 0.16

    var laneAlpha: Double = 0
    var smoothedLeft: [Point] = []
    var smoothedRight: [Point] = []

    var surroundingItems: [AnimatedSurrounding] = []
    var leftBSMAlpha: Double = 0
    var rightBSMAlpha: Double = 0

    func step(frame: RoadFrame?, cameraActive: Bool, speedKmh: Int?, now: Date) {
        let dt: Double
        if let prev = lastTick {
            dt = min(0.05, max(0.001, now.timeIntervalSince(prev)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTick = now

        let targetNight = AmbientLighting.nightFactor(for: now)
        let lightLerp = 1.0 - exp(-dt * 3.0)
        nightFactor += (targetNight - nightFactor) * lightLerp

        let liveSpeed = Double(max(0, speedKmh ?? 0))
        if liveSpeed >= 2 {
            roadOffset = (roadOffset + (liveSpeed / 3.6) * dt * 0.24).truncatingRemainder(dividingBy: 1.0)
        }

        guard cameraActive else {
            leadAlpha = max(0, leadAlpha - dt * 4.0)
            if leadAlpha < 0.01 { leadVisible = false }
            laneAlpha = max(0, laneAlpha - dt * 4.0)
            leftBSMAlpha = max(0, leftBSMAlpha - dt * 4.0)
            rightBSMAlpha = max(0, rightBSMAlpha - dt * 4.0)
            for idx in surroundingItems.indices {
                surroundingItems[idx].alpha = max(0, surroundingItems[idx].alpha - dt * 4.0)
            }
            surroundingItems.removeAll { $0.alpha < 0.01 }
            return
        }

        radarPhase = (radarPhase + dt * 0.65).truncatingRemainder(dividingBy: 1.0)
        bsmPhase = (bsmPhase + dt * 2.8).truncatingRemainder(dividingBy: 1.0)


        // Exponential critically-damped visual smoothing (~60fps) between AI frames.
        let posLerp = 1.0 - exp(-dt * 7.5)

        if let lead = frame?.boxes.first {
            let targetX = lead.center
            let targetY = lead.y2
            let targetW = max(0.06, lead.x2 - lead.x1)
            if !leadVisible || leadAlpha < 0.05 {
                leadCenterX = targetX
                leadBottomY = targetY
                leadWidth = targetW
                leadVisible = true
            } else {
                leadCenterX += (targetX - leadCenterX) * posLerp
                leadBottomY += (targetY - leadBottomY) * posLerp
                leadWidth += (targetW - leadWidth) * posLerp
            }
            leadAlpha = min(1.0, leadAlpha + dt * 5.0)
        } else {
            leadAlpha = max(0.0, leadAlpha - dt * 3.5)
            if leadAlpha < 0.01 { leadVisible = false }
        }

        // Smooth real adjacent-lane vehicles detected by YOLOP
        let incoming = frame?.surrounding ?? []
        var activeIDs = Set<Int>()
        for sv in incoming {
            activeIDs.insert(sv.id)
            let tx = sv.box.center
            let ty = sv.box.y2
            let tw = max(0.04, sv.box.x2 - sv.box.x1)
            if let idx = surroundingItems.firstIndex(where: { $0.id == sv.id }) {
                surroundingItems[idx].centerX += (tx - surroundingItems[idx].centerX) * posLerp
                surroundingItems[idx].bottomY += (ty - surroundingItems[idx].bottomY) * posLerp
                surroundingItems[idx].width += (tw - surroundingItems[idx].width) * posLerp
                surroundingItems[idx].side = sv.side
                surroundingItems[idx].kind = sv.kind
                surroundingItems[idx].inBlindSpot = sv.inBlindSpot
                surroundingItems[idx].alpha = min(1.0, surroundingItems[idx].alpha + dt * 5.0)
            } else {
                surroundingItems.append(AnimatedSurrounding(
                    id: sv.id,
                    centerX: tx,
                    bottomY: ty,
                    width: tw,
                    side: sv.side,
                    kind: sv.kind,
                    inBlindSpot: sv.inBlindSpot,
                    alpha: 0.20
                ))
            }
        }
        for idx in surroundingItems.indices where !activeIDs.contains(surroundingItems[idx].id) {
            surroundingItems[idx].alpha = max(0, surroundingItems[idx].alpha - dt * 4.5)
        }
        surroundingItems.removeAll { $0.alpha < 0.01 }

        let hasLeftBSM = surroundingItems.contains { $0.side == .left && $0.inBlindSpot && $0.alpha > 0.25 }
        let hasRightBSM = surroundingItems.contains { $0.side == .right && $0.inBlindSpot && $0.alpha > 0.25 }
        leftBSMAlpha = hasLeftBSM ? min(1.0, leftBSMAlpha + dt * 6.0) : max(0.0, leftBSMAlpha - dt * 5.0)
        rightBSMAlpha = hasRightBSM ? min(1.0, rightBSMAlpha + dt * 6.0) : max(0.0, rightBSMAlpha - dt * 5.0)

        if let lane = frame?.lanes, lane.left.count >= 2, lane.right.count >= 2 {
            if smoothedLeft.count != lane.left.count || laneAlpha < 0.05 {
                smoothedLeft = lane.left
                smoothedRight = lane.right
            } else {
                for i in 0..<lane.left.count {
                    smoothedLeft[i] = Point(
                        x: smoothedLeft[i].x + (lane.left[i].x - smoothedLeft[i].x) * posLerp,
                        y: smoothedLeft[i].y + (lane.left[i].y - smoothedLeft[i].y) * posLerp
                    )
                }
                for i in 0..<lane.right.count {
                    smoothedRight[i] = Point(
                        x: smoothedRight[i].x + (lane.right[i].x - smoothedRight[i].x) * posLerp,
                        y: smoothedRight[i].y + (lane.right[i].y - smoothedRight[i].y) * posLerp
                    )
                }
            }
            laneAlpha = min(1.0, laneAlpha + dt * 4.5)
        } else {
            laneAlpha = max(0.0, laneAlpha - dt * 3.0)
            if laneAlpha < 0.01 {
                smoothedLeft = []
                smoothedRight = []
            }
        }
    }
}

// Clean 3D Spatial Honda SENSING ADAS View (approved minimalist layout):
// - Deep obsidian-slate 3D highway corridor + open atmospheric horizon glow (ZERO buildings)
// - Glowing #6BD1FF / #FF9F0A ego corridor, spatial distance bands, 3D guardrails & sleek streetlights
// - Real YOLOP lead vehicle (with 3D floor halo, corner lock frame, ACC radar wavefronts & distance tag)
//   and real YOLOP adjacent-lane vehicles (cars/motorbikes + pulsing amber 3D blind-spot arcs)
// - Minimalist HUD: ONLY top-center GPS speed and floating lead distance tag (zero corner boxes/gear badge)
struct RoadView: View {
    let frame: RoadFrame?
    let cameraActive: Bool
    let speedKmh: Int?
    let distanceMetres: Int?
    var caution: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var anim = RoadDisplayAnimator()

    private var gear: DriveGear {
        DriveGear.resolve(cameraActive: cameraActive, speedKmh: speedKmh)
    }

    var body: some View {
        // Animate smoothly at 60fps when camera is active OR vehicle is moving via GPS (paused when parked for thermal safety).
        let isIdleWithoutCamera = !cameraActive && (speedKmh ?? 0) < 2
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: isIdleWithoutCamera || reduceMotion)) { timeline in
            Canvas { ctx, size in
                anim.step(frame: frame, cameraActive: cameraActive, speedKmh: speedKmh, now: timeline.date)
                drawScene(ctx: ctx, size: size)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let sp = speedKmh.map { "\($0) km/h" } ?? "Chờ GPS"
        if let d = distanceMetres {
            return "ADAS 3D · \(sp) · Xe trước khoảng \(d) mét"
        }
        return "ADAS 3D · \(sp)"
    }

    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private func lerpColor(_ day: (Double, Double, Double), _ night: (Double, Double, Double), t: Double, opacity: Double = 1.0) -> Color {
        Color(
            red: lerp(day.0, night.0, t) / 255.0,
            green: lerp(day.1, night.1, t) / 255.0,
            blue: lerp(day.2, night.2, t) / 255.0,
            opacity: opacity
        )
    }

    private func drawScene(ctx: GraphicsContext, size: CGSize) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let isTall = h > w * 0.85

        let speedFontSize = max(24, h * (isTall ? 0.118 : 0.138))
        let unitFontSize = max(9.5, h * (isTall ? 0.030 : 0.034))
        let speedY = max(speedFontSize * 0.62 + 4, h * (isTall ? 0.115 : 0.130))
        let unitY = max(speedY + speedFontSize * 0.54 + unitFontSize * 0.5, h * (isTall ? 0.185 : 0.210))

        let horizonY = max(unitY + 8, h * (isTall ? 0.225 : 0.245))
        let bottomY = h * 1.0
        let egoY = h * (isTall ? 0.815 : 0.805)
        let egoX = w * 0.5
        let nf = anim.nightFactor
        let isParked = gear == .park

        let iceBlue = Color(red: 0.42, green: 0.82, blue: 1.0)
        let mintGreen = Color(red: 0.65, green: 0.92, blue: 0.82)
        let amberWarn = Color(red: 1.0, green: 0.62, blue: 0.04)
        let activeAccent = caution ? amberWarn : mintGreen
        let corridorAccent = caution ? amberWarn : iceBlue

        // 1. Seamless Deep Obsidian-Slate 3D Atmosphere (ZERO clipped horizon bands, ZERO buildings)
        let horizonStop = min(0.45, max(0.18, horizonY / h))
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: lerpColor((14, 20, 30), (4, 7, 13), t: nf), location: 0.0),
                    .init(color: lerpColor((22, 32, 46), (8, 15, 26), t: nf), location: horizonStop),
                    .init(color: lerpColor((16, 24, 36), (6, 10, 18), t: nf), location: min(0.82, horizonStop + 0.34)),
                    .init(color: lerpColor((12, 18, 28), (4, 7, 14), t: nf), location: 1.0)
                ]),
                startPoint: CGPoint(x: w * 0.5, y: 0),
                endPoint: CGPoint(x: w * 0.5, y: h)
            )
        )

        // Full-canvas unclipped radial glow so atmosphere fades smoothly to 0 with zero hard edges
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: lerpColor((72, 118, 168), (34, 78, 128), t: nf, opacity: 0.18), location: 0.0),
                    .init(color: lerpColor((54, 92, 136), (22, 54, 92), t: nf, opacity: 0.06), location: 0.52),
                    .init(color: Color.clear, location: 1.0)
                ]),
                center: CGPoint(x: w * 0.5, y: horizonY),
                startRadius: 2,
                endRadius: max(w * 0.58, h * 0.42)
            )
        )

        // Coordinate mapping from camera road space (y: 0.36...0.94) to 3D viewport
        let padX = w * 0.04
        let roadW = max(1, w - padX * 2)
        let roadH = max(1, bottomY - horizonY)

        func mapPoint(_ q: Point) -> CGPoint {
            let normY = min(1.0, max(0.0, (q.y - 0.36) / 0.58))
            return CGPoint(x: padX + CGFloat(q.x) * roadW, y: horizonY + CGFloat(normY) * roadH)
        }

        func smoothPath(_ pts: [Point]) -> Path {
            var path = Path()
            guard let first = pts.first else { return path }
            path.move(to: mapPoint(first))
            if pts.count > 2 {
                for i in 1..<(pts.count - 1) {
                    let a = mapPoint(pts[i])
                    let b = mapPoint(pts[i + 1])
                    path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
                }
            }
            if let last = pts.last { path.addLine(to: mapPoint(last)) }
            return path
        }

        // 2a. Ambient 3D Highway Backdrop (always visible when camera is off or lanes not yet locked;
        //     fades smoothly out from Color.clear at horizonY with ZERO hard edges — NEVER fabricates lead vehicles or distances).
        let ambientAlpha = max(0.0, 1.0 - anim.laneAlpha)
        if ambientAlpha > 0.02 {
            let cx = w * 0.5
            let deckTopHW = w * 0.13
            let deckBotHW = w * 0.72
            let egoTopHW = w * 0.055
            let egoBotHW = w * 0.245

            var ambDeck = Path()
            ambDeck.move(to: CGPoint(x: cx - deckTopHW, y: horizonY))
            ambDeck.addLine(to: CGPoint(x: cx + deckTopHW, y: horizonY))
            ambDeck.addLine(to: CGPoint(x: cx + deckBotHW, y: bottomY))
            ambDeck.addLine(to: CGPoint(x: cx - deckBotHW, y: bottomY))
            ambDeck.closeSubpath()
            ctx.fill(
                ambDeck,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: lerpColor((30, 44, 62), (16, 28, 46), t: nf, opacity: 0.78 * ambientAlpha), location: 0.30),
                        .init(color: lerpColor((20, 30, 44), (10, 18, 32), t: nf, opacity: 0.96 * ambientAlpha), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                )
            )

            // Scrolling asphalt depth ripples synced to live GPS speed
            for seg in 0..<6 {
                let t = (Double(seg) / 6.0 + anim.roadOffset / 6.0).truncatingRemainder(dividingBy: 1.0)
                if t < 0.10 { continue }
                let p = pow(t, 1.55)
                let py = horizonY + CGFloat(p) * (bottomY - horizonY)
                let hw = deckTopHW + (deckBotHW - deckTopHW) * CGFloat(p)
                var ripple = Path()
                ripple.move(to: CGPoint(x: cx - hw, y: py))
                ripple.addLine(to: CGPoint(x: cx + hw, y: py))
                ctx.stroke(
                    ripple,
                    with: .color(iceBlue.opacity(0.11 * ambientAlpha * sin(t * .pi))),
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                )
            }

            // Soft glowing ego corridor (fades smoothly to Color.clear at horizonY)
            var ambCorridor = Path()
            ambCorridor.move(to: CGPoint(x: cx - egoTopHW, y: horizonY))
            ambCorridor.addLine(to: CGPoint(x: cx + egoTopHW, y: horizonY))
            ambCorridor.addLine(to: CGPoint(x: cx + egoBotHW, y: bottomY))
            ambCorridor.addLine(to: CGPoint(x: cx - egoBotHW, y: bottomY))
            ambCorridor.closeSubpath()
            ctx.fill(
                ambCorridor,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: iceBlue.opacity(0.11 * ambientAlpha), location: 0.45),
                        .init(color: iceBlue.opacity(0.20 * ambientAlpha), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                )
            )

            // Adjacent dashed dividers moving smoothly with GPS speed
            for side in [-1.0, 1.0] {
                let s = CGFloat(side)
                for seg in 0..<8 {
                    let t0 = (Double(seg) / 8.0 + anim.roadOffset / 8.0).truncatingRemainder(dividingBy: 1.0)
                    let t1 = min(1.0, t0 + 0.064)
                    if t0 < 0.08 || t1 <= t0 { continue }
                    let p0 = CGFloat(pow(t0, 1.5))
                    let p1 = CGFloat(pow(t1, 1.5))
                    let y0 = horizonY + p0 * (bottomY - horizonY)
                    let y1 = horizonY + p1 * (bottomY - horizonY)
                    let x0 = cx + s * (egoTopHW * 2.1 + (egoBotHW * 2.05 - egoTopHW * 2.1) * p0)
                    let x1 = cx + s * (egoTopHW * 2.1 + (egoBotHW * 2.05 - egoTopHW * 2.1) * p1)
                    var dash = Path()
                    dash.move(to: CGPoint(x: x0, y: y0))
                    dash.addLine(to: CGPoint(x: x1, y: y1))
                    ctx.stroke(
                        dash,
                        with: .color(Color.white.opacity(0.32 * ambientAlpha * min(1.0, t0 * 2.2))),
                        style: StrokeStyle(lineWidth: 1.3 + p0 * 1.4, lineCap: .round)
                    )
                }
            }

            // Crisp converging ego lane lines (soft ice-blue halo + bright white-ice core)
            var ambLines = Path()
            ambLines.move(to: CGPoint(x: cx - egoTopHW, y: horizonY))
            ambLines.addLine(to: CGPoint(x: cx - egoBotHW, y: bottomY))
            ambLines.move(to: CGPoint(x: cx + egoTopHW, y: horizonY))
            ambLines.addLine(to: CGPoint(x: cx + egoBotHW, y: bottomY))
            ctx.stroke(
                ambLines,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: iceBlue.opacity(0.24 * ambientAlpha), location: 0.35),
                        .init(color: iceBlue.opacity(0.34 * ambientAlpha), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                ),
                style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
            )
            ctx.stroke(
                ambLines,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: iceBlue.opacity(0.62 * ambientAlpha), location: 0.30),
                        .init(color: Color.white.opacity(0.92 * ambientAlpha), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                ),
                style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
            )

            // Subtle outer highway shoulder lines
            var ambOuter = Path()
            ambOuter.move(to: CGPoint(x: cx - deckTopHW, y: horizonY))
            ambOuter.addLine(to: CGPoint(x: cx - deckBotHW, y: bottomY))
            ambOuter.move(to: CGPoint(x: cx + deckTopHW, y: horizonY))
            ambOuter.addLine(to: CGPoint(x: cx + deckBotHW, y: bottomY))
            ctx.stroke(
                ambOuter,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.clear, location: 0.0),
                        .init(color: iceBlue.opacity(0.28 * ambientAlpha), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: cx, y: horizonY),
                    endPoint: CGPoint(x: cx, y: bottomY)
                ),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
            )
        }

        // 2b. Real YOLOP 3D Highway Deck, Glowing Ego Corridor, Spatial Depth Grid, Guardrails & Streetlights
        // Strictly anchored to real observed YOLOP lanes when camera is active and lanes are detected
        if !isParked && anim.laneAlpha > 0.02 && anim.smoothedLeft.count >= 2 && anim.smoothedRight.count >= 2 {
            let la = anim.laneAlpha
            let leftPts = anim.smoothedLeft
            let rightPts = anim.smoothedRight

            // Outer 3-lane highway deck boundaries (2.75x ego half-width)
            var deckLeft: [Point] = []
            var deckRight: [Point] = []
            for (lp, rp) in zip(leftPts, rightPts) {
                let cx = (lp.x + rp.x) * 0.5
                let hw = (rp.x - lp.x) * 0.5
                deckLeft.append(Point(x: cx - hw * 2.75, y: lp.y))
                deckRight.append(Point(x: cx + hw * 2.75, y: rp.y))
            }

            var deckArea = Path()
            let deckAll = deckLeft + Array(deckRight.reversed())
            for (i, q) in deckAll.enumerated() {
                if i == 0 { deckArea.move(to: mapPoint(q)) } else { deckArea.addLine(to: mapPoint(q)) }
            }
            deckArea.closeSubpath()
            ctx.fill(
                deckArea,
                with: .linearGradient(
                    Gradient(colors: [
                        lerpColor((30, 42, 58), (10, 18, 30), t: nf, opacity: 0.0),
                        lerpColor((34, 48, 66), (14, 24, 40), t: nf, opacity: 0.82 * la),
                        lerpColor((24, 34, 48), (10, 18, 30), t: nf, opacity: 0.96 * la)
                    ]),
                    startPoint: CGPoint(x: w * 0.5, y: horizonY),
                    endPoint: CGPoint(x: w * 0.5, y: bottomY)
                )
            )

            // Subtle scrolling asphalt speed ripples across the 3-lane deck
            if let lFirst = leftPts.first, let lLast = leftPts.last, lLast.y > lFirst.y {
                let ySpan = lLast.y - lFirst.y
                for seg in 0..<7 {
                    let t = (Double(seg) / 7.0 + anim.roadOffset / 7.0).truncatingRemainder(dividingBy: 1.0)
                    if t < 0.08 { continue }
                    let y = lFirst.y + pow(t, 1.42) * ySpan
                    guard let lx = RoadGeometry.x(at: y, on: leftPts),
                          let rx = RoadGeometry.x(at: y, on: rightPts) else { continue }
                    let cx = (lx + rx) * 0.5
                    let hw = (rx - lx) * 0.5
                    var ripple = Path()
                    ripple.move(to: mapPoint(Point(x: cx - hw * 2.65, y: y)))
                    ripple.addLine(to: mapPoint(Point(x: cx + hw * 2.65, y: y)))
                    ctx.stroke(
                        ripple,
                        with: .color(iceBlue.opacity(0.09 * la * sin(t * .pi))),
                        style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                    )
                }
            }

            // Honda SENSING glowing ego-lane corridor
            var egoArea = Path()
            let egoAll = leftPts + Array(rightPts.reversed())
            for (i, q) in egoAll.enumerated() {
                if i == 0 { egoArea.move(to: mapPoint(q)) } else { egoArea.addLine(to: mapPoint(q)) }
            }
            egoArea.closeSubpath()
            ctx.fill(
                egoArea,
                with: .linearGradient(
                    Gradient(colors: [
                        corridorAccent.opacity(0.0),
                        corridorAccent.opacity((caution ? 0.22 : 0.16) * la),
                        corridorAccent.opacity((caution ? 0.14 : 0.10) * la)
                    ]),
                    startPoint: CGPoint(x: w * 0.5, y: horizonY),
                    endPoint: CGPoint(x: w * 0.5, y: bottomY)
                )
            )

            // Spatial distance depth bands inside ego corridor (10m–40m visual pacing)
            if let lFirst = leftPts.first, let lLast = leftPts.last, lLast.y > lFirst.y {
                let ySpan = lLast.y - lFirst.y
                for (idx, frac) in [0.22, 0.42, 0.64, 0.84].enumerated() {
                    let y = lFirst.y + frac * ySpan
                    guard let lx = RoadGeometry.x(at: y, on: leftPts),
                          let rx = RoadGeometry.x(at: y, on: rightPts) else { continue }
                    let inset = (rx - lx) * 0.08
                    var band = Path()
                    band.move(to: mapPoint(Point(x: lx + inset, y: y)))
                    band.addLine(to: mapPoint(Point(x: rx - inset, y: y)))
                    let bandColor = (caution && idx >= 2) ? amberWarn : iceBlue
                    ctx.stroke(
                        band,
                        with: .color(bandColor.opacity((0.14 + Double(idx) * 0.05) * la)),
                        style: StrokeStyle(lineWidth: 1.15, lineCap: .round)
                    )
                }
            }

            // Outer shoulders + scrolling dashed adjacent lane dividers
            for outer in [deckLeft, deckRight] {
                ctx.stroke(
                    smoothPath(outer),
                    with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.0), iceBlue.opacity(0.26 * la)]),
                        startPoint: CGPoint(x: w * 0.5, y: horizonY),
                        endPoint: CGPoint(x: w * 0.5, y: bottomY)
                    ),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                )
            }

            if let lFirst = leftPts.first, let lLast = leftPts.last, lLast.y > lFirst.y {
                let ySpan = lLast.y - lFirst.y
                for mult in [-1.85, 1.85] {
                    for seg in 0..<7 {
                        let t0 = (Double(seg) / 7.0 + anim.roadOffset / 7.0).truncatingRemainder(dividingBy: 1.0)
                        let t1 = min(1.0, t0 + 0.055)
                        if t0 < 0.08 || t1 <= t0 { continue }
                        let y0 = lFirst.y + pow(t0, 1.38) * ySpan
                        let y1 = lFirst.y + pow(t1, 1.38) * ySpan
                        guard let lx0 = RoadGeometry.x(at: y0, on: leftPts),
                              let rx0 = RoadGeometry.x(at: y0, on: rightPts),
                              let lx1 = RoadGeometry.x(at: y1, on: leftPts),
                              let rx1 = RoadGeometry.x(at: y1, on: rightPts) else { continue }
                        let x0 = (lx0 + rx0) * 0.5 + mult * ((rx0 - lx0) * 0.5)
                        let x1 = (lx1 + rx1) * 0.5 + mult * ((rx1 - lx1) * 0.5)
                        var dash = Path()
                        dash.move(to: mapPoint(Point(x: x0, y: y0)))
                        dash.addLine(to: mapPoint(Point(x: x1, y: y1)))
                        ctx.stroke(
                            dash,
                            with: .color(Color.white.opacity(0.24 * la * t0)),
                            style: StrokeStyle(lineWidth: CGFloat(1.1 + t0 * 0.9), lineCap: .round)
                        )
                    }
                }

                // 3D Perspective Roadside Guardrails (beam + posts + glowing blue reflectors)
                for sideSign in [-1.0, 1.0] {
                    let railMult = sideSign * 2.90
                    var topBeam = Path()
                    var started = false
                    for i in 0..<leftPts.count {
                        let lp = leftPts[i]
                        let rp = rightPts[i]
                        let cx = (lp.x + rp.x) * 0.5
                        let hw = (rp.x - lp.x) * 0.5
                        let frac = Double(i) / Double(max(1, leftPts.count - 1))
                        let basePt = mapPoint(Point(x: cx + railMult * hw, y: lp.y))
                        let postH = CGFloat(4.0 + pow(frac, 1.45) * Double(h) * 0.055)
                        let beamPt = CGPoint(x: basePt.x, y: basePt.y - postH)
                        if !started {
                            topBeam.move(to: beamPt)
                            started = true
                        } else {
                            topBeam.addLine(to: beamPt)
                        }
                    }
                    ctx.stroke(
                        topBeam,
                        with: .linearGradient(
                            Gradient(colors: [
                                Color.white.opacity(0.0),
                                Color(red: 0.48, green: 0.62, blue: 0.78).opacity(0.55 * la),
                                Color(red: 0.68, green: 0.80, blue: 0.92).opacity(0.75 * la)
                            ]),
                            startPoint: CGPoint(x: w * 0.5, y: horizonY),
                            endPoint: CGPoint(x: w * 0.5, y: bottomY)
                        ),
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                    )

                    // Scrolling guardrail posts + crisp ice-blue reflectors
                    for seg in 0..<8 {
                        let t = (Double(seg) / 8.0 + anim.roadOffset / 8.0).truncatingRemainder(dividingBy: 1.0)
                        if t < 0.09 { continue }
                        let y = lFirst.y + pow(t, 1.45) * ySpan
                        guard let lx = RoadGeometry.x(at: y, on: leftPts),
                              let rx = RoadGeometry.x(at: y, on: rightPts) else { continue }
                        let cx = (lx + rx) * 0.5
                        let hw = (rx - lx) * 0.5
                        let basePt = mapPoint(Point(x: cx + railMult * hw, y: y))
                        let postH = CGFloat(4.0 + pow(t, 1.45) * Double(h) * 0.055)
                        var post = Path()
                        post.move(to: basePt)
                        post.addLine(to: CGPoint(x: basePt.x, y: basePt.y - postH))
                        ctx.stroke(
                            post,
                            with: .color(Color(red: 0.34, green: 0.46, blue: 0.60).opacity(0.65 * la * t)),
                            style: StrokeStyle(lineWidth: CGFloat(1.0 + t * 1.4), lineCap: .round)
                        )
                        // Reflector dot
                        let refR = CGFloat(1.2 + t * 1.5)
                        let refRect = CGRect(x: basePt.x - refR, y: basePt.y - postH - refR * 0.5, width: refR * 2, height: refR * 1.2)
                        ctx.fill(Path(roundedRect: refRect, cornerRadius: 1), with: .color(iceBlue.opacity(0.88 * la * t)))
                    }

                    // Sleek Overhead Roadside Streetlights (zero buildings, clean depth)
                    let poleMult = sideSign * 3.18
                    for seg in 0..<3 {
                        let t = (Double(seg) / 3.0 + anim.roadOffset / 3.0).truncatingRemainder(dividingBy: 1.0)
                        if t < 0.10 { continue }
                        let y = lFirst.y + pow(t, 1.55) * ySpan
                        guard let lx = RoadGeometry.x(at: y, on: leftPts),
                              let rx = RoadGeometry.x(at: y, on: rightPts) else { continue }
                        let cx = (lx + rx) * 0.5
                        let hw = (rx - lx) * 0.5
                        let basePt = mapPoint(Point(x: cx + poleMult * hw, y: y))
                        let mastH = CGFloat(16.0 + pow(t, 1.45) * Double(h) * 0.34)
                        let armLen = CGFloat(sideSign < 0 ? 1.0 : -1.0) * CGFloat(6.0 + t * Double(w) * 0.055)
                        let topPt = CGPoint(x: basePt.x, y: basePt.y - mastH)
                        let lampPt = CGPoint(x: topPt.x + armLen, y: topPt.y)

                        var polePath = Path()
                        polePath.move(to: basePt)
                        polePath.addLine(to: topPt)
                        polePath.addLine(to: lampPt)
                        ctx.stroke(
                            polePath,
                            with: .color(Color(red: 0.30, green: 0.40, blue: 0.54).opacity(0.55 * la * t)),
                            style: StrokeStyle(lineWidth: CGFloat(1.0 + t * 1.8), lineCap: .round, lineJoin: .round)
                        )

                        // Crisp LED lamp bar
                        let lampW = CGFloat(5.0 + t * 9.0)
                        let lampH = CGFloat(1.8 + t * 1.4)
                        let lampRect = CGRect(x: lampPt.x - lampW * 0.5, y: lampPt.y - lampH * 0.5, width: lampW, height: lampH)
                        ctx.fill(Path(roundedRect: lampRect, cornerRadius: 1), with: .color(Color(red: 0.88, green: 0.96, blue: 1.0).opacity(0.85 * la * t)))

                        // Subtle ambient road light pool (stronger at night)
                        let poolOpacity = (0.04 + nf * 0.14) * la * t
                        if poolOpacity > 0.01 {
                            let poolX = basePt.x + armLen * 1.25
                            let poolR = CGFloat(12.0 + t * Double(w) * 0.10)
                            let poolRect = CGRect(x: poolX - poolR, y: basePt.y - poolR * 0.35, width: poolR * 2, height: poolR * 0.70)
                            ctx.fill(
                                Path(ellipseIn: poolRect),
                                with: .radialGradient(
                                    Gradient(colors: [iceBlue.opacity(poolOpacity), Color.clear]),
                                    center: CGPoint(x: poolX, y: basePt.y),
                                    startRadius: 1,
                                    endRadius: poolR
                                )
                            )
                        }
                    }
                }
            }

            // Crisp glowing Honda SENSING ego lane rails (bright white-ice gradient)
            for side in [leftPts, rightPts] {
                ctx.stroke(
                    smoothPath(side),
                    with: .linearGradient(
                        Gradient(colors: [
                            corridorAccent.opacity(0.08 * la),
                            Color(red: 0.88, green: 0.96, blue: 1.0).opacity(0.76 * la),
                            Color.white.opacity(0.96 * la)
                        ]),
                        startPoint: CGPoint(x: w * 0.5, y: horizonY),
                        endPoint: CGPoint(x: w * 0.5, y: bottomY)
                    ),
                    style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)
                )
            }
        } else if !isParked, let partials = frame?.partialLanes, !partials.isEmpty {
            for tracePts in partials {
                ctx.stroke(
                    smoothPath(tracePts),
                    with: .color(iceBlue.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round, dash: [6, 5])
                )
            }
        }

        // 3. Natural Auto Time-of-Day LED Headlight Projection (100% unclipped radial glow — ZERO horizontal cut edge)
        let headlightStrength = isParked ? nf * 0.14 : (0.05 + nf * 0.46)
        if headlightStrength > 0.04 {
            let beamLen = max(24, (egoY - horizonY) * CGFloat(0.32 + nf * 0.22))
            let beamSpread = w * (isTall ? 0.26 : 0.20) * CGFloat(1.0 + nf * 0.30)
            for side in [-1.0, 1.0] {
                let originX = egoX + CGFloat(side) * (isTall ? 15 : 17)
                let originY = egoY - (isTall ? 36 : 32)
                let cx = originX + CGFloat(side) * beamSpread * 0.20
                let cy = originY - beamLen * 0.36
                let maxSafeRad = max(18, cy - horizonY * 0.20)
                let rad = min(maxSafeRad, max(beamSpread * 0.50, beamLen * 0.48))
                ctx.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.88, green: 0.96, blue: 1.0).opacity(0.16 * headlightStrength),
                            Color(red: 0.68, green: 0.86, blue: 1.0).opacity(0.07 * headlightStrength),
                            iceBlue.opacity(0.018 * headlightStrength),
                            Color.clear
                        ]),
                        center: CGPoint(x: cx, y: cy),
                        startRadius: 2,
                        endRadius: rad
                    )
                )
            }
        }

        // Resolve ego Honda City RS 3D icon size first so radar rays & BSM arcs align cleanly
        let egoResolved = ctx.resolve(Image("CityRSEgo3D"))
        let egoAspect = egoResolved.size.width > 0 ? (egoResolved.size.height / egoResolved.size.width) : 1.115
        let egoW = isTall ? min(w * 0.28, 110) : min(w * 0.155, max(46, h * 0.35))
        let egoH = egoW * egoAspect
        let noseY = egoY - egoH * 0.44

        // 4. Real Adjacent-Lane 3D Surrounding Vehicles (detected directly by YOLOP Core ML)
        let leadResolved = ctx.resolve(Image("LeadSedan3D"))
        let leadAspect = leadResolved.size.width > 0 ? (leadResolved.size.height / leadResolved.size.width) : 1.18

        if !isParked && !anim.surroundingItems.isEmpty {
            let sortedSurrounding = anim.surroundingItems.sorted { $0.bottomY < $1.bottomY }
            for sv in sortedSurrounding {
                let pt = mapPoint(Point(x: sv.centerX, y: sv.bottomY))
                let sy = min(bottomY - 16, max(horizonY + 18, pt.y - 8))
                let sx = min(w - 22, max(22, pt.x))
                let haloColor = sv.inBlindSpot ? amberWarn : iceBlue

                if sv.kind == .motorbike {
                    let mw = max(14, min(isTall ? w * 0.08 : w * 0.055, CGFloat(sv.width) * roadW * 0.72))
                    let mh = mw * 1.95
                    // Floor halo ring
                    let ringRect = CGRect(x: sx - mw * 0.95, y: sy + mh * 0.18, width: mw * 1.90, height: mw * 0.72)
                    ctx.stroke(
                        Path(ellipseIn: ringRect),
                        with: .color(haloColor.opacity((sv.inBlindSpot ? 0.75 : 0.34) * sv.alpha)),
                        lineWidth: sv.inBlindSpot ? 1.8 : 1.2
                    )
                    // Sculpted 3D motorbike + rider vector icon
                    drawMotorbike3D(ctx: ctx, center: CGPoint(x: sx, y: sy), width: mw, height: mh, alpha: sv.alpha)
                } else {
                    let sw = max(26, min(isTall ? w * 0.21 : w * 0.125, CGFloat(sv.width) * roadW * 0.82))
                    let sh = sw * leadAspect
                    // Translucent 3D floor halo ring
                    let ringRect = CGRect(x: sx - sw * 0.64, y: sy + sh * 0.16, width: sw * 1.28, height: sh * 0.34)
                    ctx.stroke(
                        Path(ellipseIn: ringRect),
                        with: .color(haloColor.opacity((sv.inBlindSpot ? 0.78 : 0.34) * sv.alpha)),
                        lineWidth: sv.inBlindSpot ? 1.9 : 1.2
                    )
                    // Soft contact shadow
                    let shadowRect = CGRect(x: sx - sw * 0.56, y: sy + sh * 0.18, width: sw * 1.12, height: sh * 0.32)
                    ctx.fill(
                        Path(ellipseIn: shadowRect),
                        with: .radialGradient(
                            Gradient(colors: [Color.black.opacity(0.62 * sv.alpha), Color.clear]),
                            center: CGPoint(x: sx, y: sy + sh * 0.34),
                            startRadius: 2,
                            endRadius: sw * 0.58
                        )
                    )
                    ctx.drawLayer { layer in
                        layer.opacity = sv.alpha * 0.88
                        layer.draw(leadResolved, in: CGRect(x: sx - sw / 2, y: sy - sh / 2, width: sw, height: sh))
                    }
                }
            }
        }

        // Compute smoothed lead vehicle screen position if visible
        let hasLead = !isParked && anim.leadVisible && anim.leadAlpha > 0.02
        let leadScreen = mapPoint(Point(x: anim.leadCenterX, y: anim.leadBottomY))
        let leadY = min(noseY - 26, max(horizonY + 20, leadScreen.y - 10))
        let leadX = min(w - 30, max(30, leadScreen.x))

        // 5. Animated 3D Curved ACC Radar Wavefronts + V-Sensor Rays (shown strictly when a real lead vehicle is locked)
        if hasLead {
            let maxReachY = hasLead ? max(horizonY + 14, leadY + 12) : (horizonY + (noseY - horizonY) * 0.42)
            let reachDist = max(22, noseY - maxReachY)
            let targetCenterX = hasLead ? leadX : egoX
            let coneHalfTop = hasLead ? max(CGFloat(anim.leadWidth) * roadW * 0.82, 42) : (w * (isTall ? 0.21 : 0.15))

            var coneClip = Path()
            coneClip.move(to: CGPoint(x: egoX - 4, y: noseY))
            coneClip.addLine(to: CGPoint(x: targetCenterX - coneHalfTop, y: maxReachY))
            coneClip.addLine(to: CGPoint(x: targetCenterX + coneHalfTop, y: maxReachY))
            coneClip.addLine(to: CGPoint(x: egoX + 4, y: noseY))
            coneClip.closeSubpath()

            ctx.drawLayer { layer in
                layer.clip(to: coneClip)
                let arcCount = 5
                for i in 0..<arcCount {
                    let prog = (Double(i) / Double(arcCount) + anim.radarPhase / Double(arcCount)).truncatingRemainder(dividingBy: 1.0)
                    let r = CGFloat(14.0 + prog * Double(reachDist) * 1.04)
                    let fade = sin(prog * .pi)
                    let alpha = (hasLead ? (caution ? 0.68 : 0.52) * anim.leadAlpha : 0.22) * fade
                    let rx = r * 1.12
                    let ry = r * 0.82
                    let center = CGPoint(x: egoX, y: noseY + 4)
                    var arc = Path()
                    let segments = 20
                    let startAngle = Double.pi * 1.15
                    let endAngle = Double.pi * 1.85
                    for s in 0...segments {
                        let ang = startAngle + (endAngle - startAngle) * (Double(s) / Double(segments))
                        let pt = CGPoint(x: center.x + rx * CGFloat(cos(ang)), y: center.y + ry * CGFloat(sin(ang)))
                        if s == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
                    }
                    let arcColor = hasLead ? activeAccent.opacity(alpha) : iceBlue.opacity(alpha)
                    layer.stroke(arc, with: .color(arcColor), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                }
            }

            // Crisp thin V-sensor guide rays
            var vRays = Path()
            vRays.move(to: CGPoint(x: egoX - 3, y: noseY))
            vRays.addLine(to: CGPoint(x: targetCenterX - coneHalfTop * 0.82, y: maxReachY + 6))
            vRays.move(to: CGPoint(x: egoX + 3, y: noseY))
            vRays.addLine(to: CGPoint(x: targetCenterX + coneHalfTop * 0.82, y: maxReachY + 6))
            ctx.stroke(
                vRays,
                with: .linearGradient(
                    Gradient(colors: [
                        corridorAccent.opacity(0.60),
                        corridorAccent.opacity(0.10)
                    ]),
                    startPoint: CGPoint(x: egoX, y: noseY),
                    endPoint: CGPoint(x: targetCenterX, y: maxReachY)
                ),
                style: StrokeStyle(lineWidth: 1.35, lineCap: .round)
            )
        }

        // 6. Locked 3D Lead Vehicle (with glowing 3D floor halo, corner lock brackets & calibrated distance tag)
        if hasLead {
            let scaledW = max(32, min(isTall ? w * 0.24 : w * 0.14, CGFloat(anim.leadWidth) * roadW * 0.88))
            let leadH = scaledW * leadAspect

            // Glowing 3D spatial floor halo ring
            let haloRect = CGRect(x: leadX - scaledW * 0.66, y: leadY + leadH * 0.15, width: scaledW * 1.32, height: leadH * 0.36)
            ctx.stroke(
                Path(ellipseIn: haloRect),
                with: .color(activeAccent.opacity((caution ? 0.82 : 0.56) * anim.leadAlpha)),
                lineWidth: caution ? 2.0 : 1.5
            )

            // Soft contact shadow
            let lShadowRect = CGRect(x: leadX - scaledW * 0.58, y: leadY + leadH * 0.18, width: scaledW * 1.16, height: leadH * 0.34)
            ctx.fill(
                Path(ellipseIn: lShadowRect),
                with: .radialGradient(
                    Gradient(colors: [Color.black.opacity(0.70 * anim.leadAlpha), Color.clear]),
                    center: CGPoint(x: leadX, y: leadY + leadH * 0.35),
                    startRadius: 2,
                    endRadius: scaledW * 0.62
                )
            )

            ctx.drawLayer { layer in
                layer.opacity = anim.leadAlpha * ((frame?.leadCoasted == true) ? 0.90 : 1.0)
                layer.draw(leadResolved, in: CGRect(x: leadX - scaledW / 2, y: leadY - leadH / 2, width: scaledW, height: leadH))
            }

            // Minimalist 3D lock corner brackets around lead car
            let bRect = CGRect(x: leadX - scaledW * 0.56, y: leadY - leadH * 0.50, width: scaledW * 1.12, height: leadH * 0.94)
            let cornerLen = max(5, min(11, scaledW * 0.18))
            var brackets = Path()
            // Top-left
            brackets.move(to: CGPoint(x: bRect.minX, y: bRect.minY + cornerLen))
            brackets.addLine(to: CGPoint(x: bRect.minX, y: bRect.minY))
            brackets.addLine(to: CGPoint(x: bRect.minX + cornerLen, y: bRect.minY))
            // Top-right
            brackets.move(to: CGPoint(x: bRect.maxX - cornerLen, y: bRect.minY))
            brackets.addLine(to: CGPoint(x: bRect.maxX, y: bRect.minY))
            brackets.addLine(to: CGPoint(x: bRect.maxX, y: bRect.minY + cornerLen))
            // Bottom-left
            brackets.move(to: CGPoint(x: bRect.minX, y: bRect.maxY - cornerLen))
            brackets.addLine(to: CGPoint(x: bRect.minX, y: bRect.maxY))
            brackets.addLine(to: CGPoint(x: bRect.minX + cornerLen, y: bRect.maxY))
            // Bottom-right
            brackets.move(to: CGPoint(x: bRect.maxX - cornerLen, y: bRect.maxY))
            brackets.addLine(to: CGPoint(x: bRect.maxX, y: bRect.maxY))
            brackets.addLine(to: CGPoint(x: bRect.maxX, y: bRect.maxY - cornerLen))
            ctx.stroke(
                brackets,
                with: .color(corridorAccent.opacity((caution ? 0.72 : 0.42) * anim.leadAlpha)),
                style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
            )

            // Crisp floating calibrated distance tag directly above lead vehicle
            if let metres = distanceMetres {
                let label = "\(metres) m"
                let fontSize = max(11, h * 0.031)
                let text = ctx.resolve(
                    Text(label)
                        .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
                        .foregroundColor(activeAccent)
                )
                let tSize = text.measure(in: size)
                let pillW = tSize.width + 16
                let pillH = max(21, tSize.height + 6)
                let pillRect = CGRect(x: leadX - pillW / 2, y: max(horizonY + 2, leadY - leadH * 0.58 - pillH), width: pillW, height: pillH)
                let pillPath = Path(roundedRect: pillRect, cornerRadius: 6)
                ctx.fill(pillPath, with: .color(Color(red: 0.03, green: 0.05, blue: 0.09).opacity(0.86 * anim.leadAlpha)))
                ctx.stroke(pillPath, with: .color(activeAccent.opacity((caution ? 0.80 : 0.55) * anim.leadAlpha)), lineWidth: 1.1)
                ctx.draw(text, at: CGPoint(x: pillRect.midX, y: pillRect.midY))
            }
        }

        // 7. Pulsing 3D Side Blind-Spot Warning Arcs (left & right of Ego Honda City RS)
        let bsmPulse = 0.55 + 0.45 * sin(anim.bsmPhase * .pi * 2.0)
        if anim.leftBSMAlpha > 0.02 {
            drawBlindSpotArc(ctx: ctx, egoX: egoX, egoY: egoY, egoW: egoW, egoH: egoH, side: -1, alpha: anim.leftBSMAlpha * bsmPulse, color: amberWarn)
        }
        if anim.rightBSMAlpha > 0.02 {
            drawBlindSpotArc(ctx: ctx, egoX: egoX, egoY: egoY, egoW: egoW, egoH: egoH, side: 1, alpha: anim.rightBSMAlpha * bsmPulse, color: amberWarn)
        }

        // 8. Centered 3D Honda City RS Ego Icon
        let egoShadowRect = CGRect(x: egoX - egoW * 0.62, y: egoY + egoH * 0.14, width: egoW * 1.24, height: egoH * 0.40)
        ctx.fill(
            Path(ellipseIn: egoShadowRect),
            with: .radialGradient(
                Gradient(colors: [Color.black.opacity(0.80), Color.black.opacity(0.30), Color.clear]),
                center: CGPoint(x: egoX, y: egoY + egoH * 0.34),
                startRadius: 4,
                endRadius: egoW * 0.70
            )
        )
        ctx.drawLayer { layer in
            layer.opacity = 1.0
            layer.draw(egoResolved, in: CGRect(x: egoX - egoW / 2, y: egoY - egoH / 2, width: egoW, height: egoH))
        }

        // Subtle red taillight reflection when stopped at 0 km/h
        if speedKmh == 0 {
            for side in [-1.0, 1.0] {
                let tx = egoX + CGFloat(side) * egoW * 0.32
                let ty = egoY + egoH * 0.24
                let r = egoW * 0.22
                ctx.fill(
                    Path(ellipseIn: CGRect(x: tx - r, y: ty - r, width: r * 2, height: r * 2)),
                    with: .radialGradient(
                        Gradient(colors: [Color(red: 1.0, green: 0.22, blue: 0.18).opacity(0.52), Color.clear]),
                        center: CGPoint(x: tx, y: ty),
                        startRadius: 1,
                        endRadius: r
                    )
                )
            }
        }

        // 9. Clean Top-Center Live GPS Speed ONLY (always shows live GPS speed even without camera; zero clutter)
        let speedStr = speedKmh.map { String($0) } ?? "—"
        let speedMuted = (speedKmh == nil || speedKmh == 0)
        let speedText = ctx.resolve(
            Text(speedStr)
                .font(.system(size: speedFontSize, weight: .light).monospacedDigit())
                .foregroundColor(speedMuted ? Color.white.opacity(0.46) : Color.white)
        )
        ctx.draw(speedText, at: CGPoint(x: w * 0.5, y: speedY))

        let unitText = ctx.resolve(
            Text("KM/H")
                .font(.system(size: unitFontSize, weight: .medium))
                .foregroundColor(Color.white.opacity(0.56))
        )
        ctx.draw(unitText, at: CGPoint(x: w * 0.5, y: unitY))
    }

    private func drawBlindSpotArc(
        ctx: GraphicsContext,
        egoX: CGFloat,
        egoY: CGFloat,
        egoW: CGFloat,
        egoH: CGFloat,
        side: CGFloat,
        alpha: Double,
        color: Color
    ) {
        let rx = egoW * 0.78
        let ry = egoH * 0.54
        let center = CGPoint(x: egoX + side * egoW * 0.16, y: egoY + egoH * 0.08)
        let startDeg: Double = side < 0 ? 142.0 : -38.0
        let endDeg: Double = side < 0 ? 218.0 : 38.0
        var arc = Path()
        let steps = 16
        for i in 0...steps {
            let deg = startDeg + (endDeg - startDeg) * (Double(i) / Double(steps))
            let rad = deg * .pi / 180.0
            let pt = CGPoint(x: center.x + rx * CGFloat(cos(rad)), y: center.y + ry * CGFloat(sin(rad)))
            if i == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
        }
        ctx.stroke(arc, with: .color(color.opacity(0.82 * alpha)), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
        ctx.stroke(arc, with: .color(color.opacity(0.28 * alpha)), style: StrokeStyle(lineWidth: 9.0, lineCap: .round))
    }

    private func drawMotorbike3D(ctx: GraphicsContext, center: CGPoint, width: CGFloat, height: CGFloat, alpha: Double) {
        let shadowRect = CGRect(x: center.x - width * 0.65, y: center.y + height * 0.22, width: width * 1.30, height: width * 0.50)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(0.58 * alpha)))

        // Rear wheel & sleek fairing body
        let bodyRect = CGRect(x: center.x - width * 0.34, y: center.y - height * 0.05, width: width * 0.68, height: height * 0.42)
        ctx.fill(
            Path(roundedRect: bodyRect, cornerRadius: width * 0.22),
            with: .color(Color(red: 0.56, green: 0.68, blue: 0.82).opacity(0.92 * alpha))
        )
        // Rider torso silhouette
        let torsoRect = CGRect(x: center.x - width * 0.36, y: center.y - height * 0.30, width: width * 0.72, height: height * 0.32)
        ctx.fill(
            Path(roundedRect: torsoRect, cornerRadius: width * 0.26),
            with: .color(Color(red: 0.28, green: 0.38, blue: 0.52).opacity(0.95 * alpha))
        )
        // Helmet sphere
        let helmR = width * 0.28
        let helmRect = CGRect(x: center.x - helmR, y: center.y - height * 0.48, width: helmR * 2, height: helmR * 2)
        ctx.fill(
            Path(ellipseIn: helmRect),
            with: .color(Color(red: 0.86, green: 0.92, blue: 0.98).opacity(0.96 * alpha))
        )
        // Crisp red tail LED
        let tailRect = CGRect(x: center.x - width * 0.16, y: center.y + height * 0.10, width: width * 0.32, height: max(2.0, height * 0.06))
        ctx.fill(Path(roundedRect: tailRect, cornerRadius: 1), with: .color(Color(red: 1.0, green: 0.24, blue: 0.20).opacity(0.95 * alpha)))
    }
}
