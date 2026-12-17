import SwiftUI
import Combine

// Smooth 60fps display-side interpolator for Honda SENSING ACC visualization.
// Interpolates visual coordinates between 2-3 Hz YOLOP updates so the 3D lead car
// and lane lines glide continuously without stepping or blinking.
// Purely visual; calibrated metric distances always come directly from RangeProfile.
final class RoadDisplayAnimator: ObservableObject {
    private var lastTick: Date?
    var radarPhase: Double = 0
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

        guard cameraActive else {
            leadAlpha = max(0, leadAlpha - dt * 4.0)
            if leadAlpha < 0.01 { leadVisible = false }
            laneAlpha = max(0, laneAlpha - dt * 4.0)
            return
        }

        radarPhase = (radarPhase + dt * 0.62).truncatingRemainder(dividingBy: 1.0)
        let activeSpeed = Double(max(0, speedKmh ?? 0))
        if activeSpeed >= 2 {
            roadOffset = (roadOffset + (activeSpeed / 3.6) * dt * 0.22).truncatingRemainder(dividingBy: 1.0)
        }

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

// Minimalist Honda SENSING ACC cluster view matching the approved design:
// - Minimalist 3D Honda City RS icon ALWAYS centered (even in P or when road is clear)
// - Matte pale ice-blue 3D clay lead car + concentric Honda SENSING radar waves & V-rays
// - Smooth automatic time-of-day ambient tone & natural LED headlight pools
// - Clean top-center GPS speed + bottom-right P / N / D gear (no R, no brake alert, no debug clutter)
struct RoadView: View {
    let frame: RoadFrame?
    let cameraActive: Bool
    let speedKmh: Int?
    let distanceMetres: Int?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var anim = RoadDisplayAnimator()

    private var gear: DriveGear {
        DriveGear.resolve(cameraActive: cameraActive, speedKmh: speedKmh)
    }

    var body: some View {
        // Animate smoothly at 60fps only while camera is active (zero animation cost when in P).
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !cameraActive || reduceMotion)) { timeline in
            Canvas { ctx, size in
                anim.step(frame: frame, cameraActive: cameraActive, speedKmh: speedKmh, now: timeline.date)
                drawScene(ctx: ctx, size: size)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let g = gear.rawValue
        let sp = cameraActive ? (speedKmh.map { "\($0) km/h" } ?? "0 km/h") : "Camera đang tắt"
        if let d = distanceMetres {
            return "ADAS · Số \(g) · \(sp) · Xe trước khoảng \(d) mét"
        }
        return "ADAS · Số \(g) · \(sp)"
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

        let speedFontSize = max(22, h * (isTall ? 0.112 : 0.132))
        let unitFontSize = max(9.5, h * (isTall ? 0.031 : 0.035))
        let gearFontSize = max(16, h * (isTall ? 0.068 : 0.075))
        let speedY = max(speedFontSize * 0.65 + 4, h * (isTall ? 0.125 : 0.135))
        let unitY = max(speedY + speedFontSize * 0.56 + unitFontSize * 0.5, h * (isTall ? 0.195 : 0.215))

        let horizonY = max(unitY + 8, h * (isTall ? 0.23 : 0.25))
        let bottomY = h * 0.99
        let egoY = h * (isTall ? 0.805 : 0.80)
        let egoX = w * 0.5
        let nf = anim.nightFactor
        let isParked = gear == .park
        let isNeutral = gear == .neutral

        // 1. Grounded matte background (soft slate in daytime -> deep obsidian at night)
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(colors: [
                    lerpColor((22, 28, 38), (6, 9, 15), t: nf),
                    lerpColor((28, 36, 48), (9, 14, 22), t: nf),
                    lerpColor((16, 21, 29), (5, 8, 13), t: nf)
                ]),
                startPoint: CGPoint(x: w / 2, y: 0),
                endPoint: CGPoint(x: w / 2, y: h)
            )
        )

        // Coordinate mapping from camera road space (y: 0.36...0.94) to cluster view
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

        // 2. Observed Ego Lane + Flanking Road Deck (never fabricates lanes when absent)
        if !isParked && anim.laneAlpha > 0.02 && anim.smoothedLeft.count >= 2 && anim.smoothedRight.count >= 2 {
            let la = anim.laneAlpha
            let leftPts = anim.smoothedLeft
            let rightPts = anim.smoothedRight

            // Derive subtle outer highway deck (2.4x ego lane width around observed center)
            var deckLeft: [Point] = []
            var deckRight: [Point] = []
            for (lp, rp) in zip(leftPts, rightPts) {
                let cx = (lp.x + rp.x) / 2
                let hw = (rp.x - lp.x) / 2
                deckLeft.append(Point(x: cx - hw * 2.4, y: lp.y))
                deckRight.append(Point(x: cx + hw * 2.4, y: rp.y))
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
                        lerpColor((34, 43, 56), (12, 18, 28), t: nf, opacity: 0.0),
                        lerpColor((38, 48, 62), (15, 22, 34), t: nf, opacity: 0.72 * la),
                        lerpColor((30, 38, 50), (12, 18, 28), t: nf, opacity: 0.90 * la)
                    ]),
                    startPoint: CGPoint(x: w / 2, y: horizonY),
                    endPoint: CGPoint(x: w / 2, y: bottomY)
                )
            )

            // Ego lane subtle carpet highlight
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
                        Color.white.opacity(0.0),
                        lerpColor((190, 214, 236), (100, 155, 205), t: nf, opacity: 0.11 * la),
                        lerpColor((200, 222, 242), (110, 170, 225), t: nf, opacity: 0.07 * la)
                    ]),
                    startPoint: CGPoint(x: w / 2, y: horizonY),
                    endPoint: CGPoint(x: w / 2, y: bottomY)
                )
            )

            // Subtle outer shoulders
            for outer in [deckLeft, deckRight] {
                ctx.stroke(
                    smoothPath(outer),
                    with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.0), Color.white.opacity(0.18 * la)]),
                        startPoint: CGPoint(x: w / 2, y: horizonY),
                        endPoint: CGPoint(x: w / 2, y: bottomY)
                    ),
                    style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
                )
            }

            // Subtle animated outer lane dashes driven by real GPS speed
            if let lFirst = leftPts.first, let lLast = leftPts.last, lLast.y > lFirst.y {
                let ySpan = lLast.y - lFirst.y
                for mult in [-1.72, 1.72] {
                    for seg in 0..<6 {
                        let t0 = (Double(seg) / 6.0 + anim.roadOffset / 6.0).truncatingRemainder(dividingBy: 1.0)
                        let t1 = min(1.0, t0 + 0.055)
                        if t0 < 0.08 || t1 <= t0 { continue }
                        let y0 = lFirst.y + pow(t0, 1.35) * ySpan
                        let y1 = lFirst.y + pow(t1, 1.35) * ySpan
                        guard let lx0 = RoadGeometry.x(at: y0, on: leftPts),
                              let rx0 = RoadGeometry.x(at: y0, on: rightPts),
                              let lx1 = RoadGeometry.x(at: y1, on: leftPts),
                              let rx1 = RoadGeometry.x(at: y1, on: rightPts) else { continue }
                        let x0 = (lx0 + rx0) / 2 + mult * ((rx0 - lx0) / 2)
                        let x1 = (lx1 + rx1) / 2 + mult * ((rx1 - lx1) / 2)
                        var dash = Path()
                        dash.move(to: mapPoint(Point(x: x0, y: y0)))
                        dash.addLine(to: mapPoint(Point(x: x1, y: y1)))
                        ctx.stroke(dash, with: .color(Color.white.opacity(0.14 * la)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    }
                }
            }

            // Crisp understated Honda SENSING ego lane lines (clean white-silver)
            for side in [leftPts, rightPts] {
                ctx.stroke(
                    smoothPath(side),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.88, green: 0.93, blue: 0.98).opacity(0.05 * la),
                            Color(red: 0.88, green: 0.93, blue: 0.98).opacity(0.68 * la),
                            Color.white.opacity(0.92 * la)
                        ]),
                        startPoint: CGPoint(x: w / 2, y: horizonY),
                        endPoint: CGPoint(x: w / 2, y: bottomY)
                    ),
                    style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round)
                )
            }
        } else if !isParked, let partials = frame?.partialLanes, !partials.isEmpty {
            for tracePts in partials {
                ctx.stroke(
                    smoothPath(tracePts),
                    with: .color(Color.white.opacity(0.38)),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [6, 5])
                )
            }
        }

        // 3. Natural, Understated Auto Time-of-Day Headlight Floor Illumination (seamless radial falloff)
        let headlightStrength = isParked ? nf * 0.20 : (0.05 + nf * 0.70)
        if headlightStrength > 0.04 {
            let beamLen = (egoY - horizonY) * CGFloat(0.42 + nf * 0.42)
            let beamSpread = w * (isTall ? 0.36 : 0.28) * CGFloat(1.1 + nf * 0.55)
            let clipRect = CGRect(x: 0, y: max(0, horizonY - 16), width: w, height: max(1, egoY - horizonY + 16))
            for side in [-1.0, 1.0] {
                let originX = egoX + CGFloat(side) * (isTall ? 17 : 20)
                let originY = egoY - (isTall ? 42 : 44)
                let cx = originX + CGFloat(side) * beamSpread * 0.25
                let cy = originY - beamLen * 0.46
                let rad = max(beamSpread * 0.65, beamLen * 0.62)
                ctx.fill(
                    Path(clipRect),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(red: 0.91, green: 0.96, blue: 1.0).opacity(0.22 * headlightStrength),
                            Color(red: 0.75, green: 0.87, blue: 1.0).opacity(0.10 * headlightStrength),
                            Color(red: 0.63, green: 0.80, blue: 1.0).opacity(0.025 * headlightStrength),
                            Color.clear
                        ]),
                        center: CGPoint(x: cx, y: cy),
                        startRadius: 2,
                        endRadius: rad
                    )
                )
            }
        }

        // Resolve ego Honda City RS 3D icon size first so radar rays originate cleanly from its nose.
        let egoResolved = ctx.resolve(Image("CityRSEgo3D"))
        let egoAspect = egoResolved.size.width > 0 ? (egoResolved.size.height / egoResolved.size.width) : 1.115
        let egoW = isTall ? min(w * 0.28, 108) : min(w * 0.15, max(44, h * 0.34))
        let egoH = egoW * egoAspect
        let noseY = egoY - egoH * 0.45

        // Compute smoothed lead vehicle screen position if visible
        let hasLead = !isParked && anim.leadVisible && anim.leadAlpha > 0.02
        let leadScreen = mapPoint(Point(x: anim.leadCenterX, y: anim.leadBottomY))
        let leadY = min(noseY - 26, max(horizonY + 20, leadScreen.y - 10))
        let leadX = min(w - 30, max(30, leadScreen.x))

        // 4. Concentric Honda SENSING ACC Radar Wave Arcs + V-Sensor Rays
        if !isParked {
            let maxReachY = hasLead ? max(horizonY + 14, leadY + 12) : (horizonY + (noseY - horizonY) * 0.44)
            let reachDist = max(22, noseY - maxReachY)
            let targetCenterX = hasLead ? leadX : egoX
            let coneHalfTop = hasLead ? max(CGFloat(anim.leadWidth) * roadW * 0.85, 44) : (w * (isTall ? 0.22 : 0.16))

            // Draw clipped concentric radar arcs
            var coneClip = Path()
            coneClip.move(to: CGPoint(x: egoX - 4, y: noseY))
            coneClip.addLine(to: CGPoint(x: targetCenterX - coneHalfTop, y: maxReachY))
            coneClip.addLine(to: CGPoint(x: targetCenterX + coneHalfTop, y: maxReachY))
            coneClip.addLine(to: CGPoint(x: egoX + 4, y: noseY))
            coneClip.closeSubpath()

            ctx.drawLayer { layer in
                layer.clip(to: coneClip)
                let arcCount = 7
                for i in 0..<arcCount {
                    let prog = (Double(i) / Double(arcCount) + anim.radarPhase / Double(arcCount)).truncatingRemainder(dividingBy: 1.0)
                    let r = CGFloat(14.0 + prog * Double(reachDist) * 1.05)
                    let fade = sin(prog * .pi)
                    let alpha = (hasLead ? 0.44 * anim.leadAlpha : 0.22) * fade
                    let rx = r * 1.15
                    let ry = r * 0.85
                    let center = CGPoint(x: egoX, y: noseY + 4)
                    var arc = Path()
                    let segments = 20
                    let startAngle = Double.pi * 1.12
                    let endAngle = Double.pi * 1.88
                    for s in 0...segments {
                        let ang = startAngle + (endAngle - startAngle) * (Double(s) / Double(segments))
                        let pt = CGPoint(x: center.x + rx * CGFloat(cos(ang)), y: center.y + ry * CGFloat(sin(ang)))
                        if s == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
                    }
                    let arcColor = hasLead
                        ? Color(red: 0.88, green: 0.46, blue: 0.42).opacity(alpha)
                        : Color(red: 0.58, green: 0.77, blue: 1.0).opacity(alpha)
                    layer.stroke(arc, with: .color(arcColor), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                }
            }

            // Thin blue-slate Honda SENSING V-rays
            var vRays = Path()
            vRays.move(to: CGPoint(x: egoX - 3, y: noseY))
            vRays.addLine(to: CGPoint(x: targetCenterX - coneHalfTop * 0.86, y: maxReachY + 6))
            vRays.move(to: CGPoint(x: egoX + 3, y: noseY))
            vRays.addLine(to: CGPoint(x: targetCenterX + coneHalfTop * 0.86, y: maxReachY + 6))
            ctx.stroke(
                vRays,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.49, green: 0.70, blue: 0.88).opacity(0.70),
                        Color(red: 0.49, green: 0.70, blue: 0.88).opacity(0.14)
                    ]),
                    startPoint: CGPoint(x: egoX, y: noseY),
                    endPoint: CGPoint(x: targetCenterX, y: maxReachY)
                ),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
            )
        }

        // 5. Locked Matte Ice-Blue 3D Clay Lead Sedan Icon
        if hasLead {
            let leadResolved = ctx.resolve(Image("LeadSedan3D"))
            let leadAspect = leadResolved.size.width > 0 ? (leadResolved.size.height / leadResolved.size.width) : 1.18
            let scaledW = max(32, min(isTall ? w * 0.24 : w * 0.14, CGFloat(anim.leadWidth) * roadW * 0.88))
            let leadH = scaledW * leadAspect

            // Soft contact shadow
            let lShadowRect = CGRect(x: leadX - scaledW * 0.58, y: leadY + leadH * 0.20, width: scaledW * 1.16, height: leadH * 0.34)
            ctx.fill(
                Path(ellipseIn: lShadowRect),
                with: .radialGradient(
                    Gradient(colors: [Color.black.opacity(0.68 * anim.leadAlpha), Color.clear]),
                    center: CGPoint(x: leadX, y: leadY + leadH * 0.37),
                    startRadius: 2,
                    endRadius: scaledW * 0.62
                )
            )

            ctx.drawLayer { layer in
                layer.opacity = anim.leadAlpha * ((frame?.leadCoasted == true) ? 0.90 : 1.0)
                layer.draw(leadResolved, in: CGRect(x: leadX - scaledW / 2, y: leadY - leadH / 2, width: scaledW, height: leadH))
            }

            // Compact calibrated distance pill ONLY when calibrated RangeProfile reading exists
            if let metres = distanceMetres {
                let label = "\(metres) m"
                let fontSize = max(11, h * 0.030)
                let text = ctx.resolve(
                    Text(label)
                        .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
                        .foregroundColor(Color(red: 0.95, green: 0.96, blue: 0.98))
                )
                let tSize = text.measure(in: size)
                let pillW = tSize.width + 16
                let pillH = max(20, tSize.height + 6)
                let pillRect = CGRect(x: leadX - pillW / 2, y: max(horizonY + 2, leadY - leadH * 0.56 - pillH), width: pillW, height: pillH)
                let pillPath = Path(roundedRect: pillRect, cornerRadius: pillH / 2)
                ctx.fill(pillPath, with: .color(Color(red: 0.04, green: 0.06, blue: 0.10).opacity(0.80 * anim.leadAlpha)))
                ctx.stroke(pillPath, with: .color(Color(red: 0.73, green: 0.88, blue: 0.97).opacity(0.35 * anim.leadAlpha)), lineWidth: 1)
                ctx.draw(text, at: CGPoint(x: pillRect.midX, y: pillRect.midY))
            }
        }

        // 6. Centered Minimalist 3D Honda City RS Ego Icon (ALWAYS VISIBLE in D, N, and P!)
        let egoShadowRect = CGRect(x: egoX - egoW * 0.62, y: egoY + egoH * 0.14, width: egoW * 1.24, height: egoH * 0.40)
        ctx.fill(
            Path(ellipseIn: egoShadowRect),
            with: .radialGradient(
                Gradient(colors: [Color.black.opacity(0.78), Color.black.opacity(0.28), Color.clear]),
                center: CGPoint(x: egoX, y: egoY + egoH * 0.34),
                startRadius: 4,
                endRadius: egoW * 0.70
            )
        )
        ctx.drawLayer { layer in
            layer.opacity = isParked ? 0.94 : 1.0
            layer.draw(egoResolved, in: CGRect(x: egoX - egoW / 2, y: egoY - egoH / 2, width: egoW, height: egoH))
        }

        // Subtle red taillight reflection when stopped at red light (N)
        if isNeutral {
            for side in [-1.0, 1.0] {
                let tx = egoX + CGFloat(side) * egoW * 0.32
                let ty = egoY + egoH * 0.24
                let r = egoW * 0.22
                ctx.fill(
                    Path(ellipseIn: CGRect(x: tx - r, y: ty - r, width: r * 2, height: r * 2)),
                    with: .radialGradient(
                        Gradient(colors: [Color(red: 1.0, green: 0.22, blue: 0.18).opacity(0.50), Color.clear]),
                        center: CGPoint(x: tx, y: ty),
                        startRadius: 1,
                        endRadius: r
                    )
                )
            }
        }

        // 7. Clean Top-Center Digital Speed (zero debug labels)
        let speedStr = isParked ? "—" : String(isNeutral ? 0 : (speedKmh ?? 0))
        let speedText = ctx.resolve(
            Text(speedStr)
                .font(.system(size: speedFontSize, weight: .semibold).monospacedDigit())
                .foregroundColor(isParked ? Color.white.opacity(0.42) : Color.white)
        )
        ctx.draw(speedText, at: CGPoint(x: w * 0.5, y: speedY))

        let unitText = ctx.resolve(
            Text("km/h")
                .font(.system(size: unitFontSize, weight: .medium))
                .foregroundColor(Color.white.opacity(0.68))
        )
        ctx.draw(unitText, at: CGPoint(x: w * 0.5, y: unitY))

        // 8. Clean Bottom-Right Gear Indicator (P / N / D ONLY — P / N / D only)
        let gearColor: Color = isParked
            ? Color(red: 0.97, green: 0.44, blue: 0.44)
            : (isNeutral ? Color(red: 0.98, green: 0.75, blue: 0.14) : Color.white)
        let gearText = ctx.resolve(
            Text(gear.rawValue)
                .font(.system(size: gearFontSize, weight: .bold))
                .foregroundColor(gearColor)
        )
        ctx.draw(gearText, at: CGPoint(x: w - (isTall ? 24 : 30), y: h - (isTall ? 24 : 24)), anchor: .center)
    }
}
