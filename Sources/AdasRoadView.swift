import UIKit

/// LaneView 3D Straight Highway ADAS View for iPhone 16 Pro (ProMotion 60Hz).
/// - Uses true native image aspect ratio (zero squashing!)
/// - Compact 48% lane-width car scaling so ego & lead cars sit cleanly inside their lane
/// - Skips redraws when hidden so Map touch stays 120fps silky smooth
final class AdasRoadView: UIView {

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var scrollPhase: CGFloat = 0
    private var observer: NSObjectProtocol?

    private let egoCarImage: UIImage? = UIImage(named: "universal_ego_3d")
    private let leadCarImage: UIImage? = UIImage(named: "lead_sedan_3d")

    /// Smooth 60fps interpolated 3D vehicle state (glides lanes/depth + silky fade-in/out)
    private struct RenderVehicle {
        let id: Int
        var vehicleType: DetectedVehicleType
        var displayLaneOffset: CGFloat
        var targetLaneOffset: CGFloat
        var displayDepth: CGFloat
        var targetDepth: CGFloat
        var alpha: CGFloat
        var isActive: Bool
        var isBraking: Bool
    }
    private var renderVehicles: [Int: RenderVehicle] = [:]
    private var displayCurvature: CGFloat = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isOpaque = true
        contentMode = .redraw
        observer = NotificationCenter.default.addObserver(
            forName: TelemetryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, !self.isHidden, self.alpha > 0.01 else { return }
            self.setNeedsDisplay()
        }
    }

    deinit {
        stopAnimation()
        if let obs = observer {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func startAnimation() {
        guard displayLink == nil else { return }
        lastTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    @objc private func handleFrame(_ link: CADisplayLink) {
        guard !isHidden else { return }
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }
        let dt = min(0.05, max(0, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp

        let snap = TelemetryStore.shared.snapshot
        var needsRedraw = false

        let speedKmh = CGFloat(snap.speedKmh ?? 0)
        if speedKmh > 0.5 {
            let speedFactor = max(0.35, speedKmh / 24.0)
            scrollPhase = (scrollPhase + CGFloat(dt) * speedFactor).truncatingRemainder(dividingBy: 1.0)
            needsRedraw = true
        }

        // Sync & smoothly interpolate AI vehicles at 60fps (fade-in, glide, fade-out)
        if snap.aiCameraActive {
            let activeIds = Set(snap.detectedVehicles.map { $0.id })
            for car in snap.detectedVehicles {
                if var rv = renderVehicles[car.id] {
                    rv.vehicleType = car.vehicleType
                    rv.targetLaneOffset = CGFloat(car.laneOffset)
                    rv.targetDepth = car.normalizedDepth
                    rv.isActive = true
                    rv.isBraking = car.isBraking
                    renderVehicles[car.id] = rv
                } else {
                    renderVehicles[car.id] = RenderVehicle(
                        id: car.id,
                        vehicleType: car.vehicleType,
                        displayLaneOffset: CGFloat(car.laneOffset),
                        targetLaneOffset: CGFloat(car.laneOffset),
                        displayDepth: car.normalizedDepth,
                        targetDepth: car.normalizedDepth,
                        alpha: 0.0,
                        isActive: true,
                        isBraking: car.isBraking
                    )
                }
            }
            for key in Array(renderVehicles.keys) {
                if !activeIds.contains(key) {
                    renderVehicles[key]?.isActive = false
                }
            }
        } else {
            for key in Array(renderVehicles.keys) {
                renderVehicles[key]?.isActive = false
            }
        }

        let posLerp = CGFloat(1.0 - exp(-dt * 8.5))
        let targetCurve = snap.aiCameraActive ? snap.roadCurvature : 0.0
        if abs(targetCurve - displayCurvature) > 0.0008 {
            displayCurvature += (targetCurve - displayCurvature) * CGFloat(1.0 - exp(-dt * 5.0))
            needsRedraw = true
        }
        let fadeInStep = CGFloat(dt * 4.2)   // ~0.24s smooth fade-in
        let fadeOutStep = CGFloat(dt * 2.8)  // ~0.36s smooth fade-out
        var toRemove: [Int] = []

        for (id, var rv) in renderVehicles {
            let prevLane = rv.displayLaneOffset
            let prevDepth = rv.displayDepth
            let prevAlpha = rv.alpha

            rv.displayLaneOffset += (rv.targetLaneOffset - rv.displayLaneOffset) * posLerp
            rv.displayDepth += (rv.targetDepth - rv.displayDepth) * posLerp

            if rv.isActive {
                rv.alpha = min(1.0, rv.alpha + fadeInStep)
            } else {
                rv.alpha = max(0.0, rv.alpha - fadeOutStep)
                if rv.alpha <= 0.01 {
                    toRemove.append(id)
                }
            }

            if abs(rv.displayLaneOffset - prevLane) > 0.0005 ||
               abs(rv.displayDepth - prevDepth) > 0.0005 ||
               abs(rv.alpha - prevAlpha) > 0.002 {
                needsRedraw = true
            }
            renderVehicles[id] = rv
        }
        for id in toRemove {
            renderVehicles.removeValue(forKey: id)
            needsRedraw = true
        }

        if needsRedraw {
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 20, rect.height > 20 else { return }

        let isDark = (traitCollection.userInterfaceStyle == .dark)
        let snap = TelemetryStore.shared.snapshot
        let laneCount = max(2, min(4, snap.autoLaneCount))
        let speedKmh = snap.speedKmh ?? 0
        let isOverspeed = speedKmh > snap.speedLimitKmh && speedKmh > 0
        let isDanger = isOverspeed || snap.fcwWarning

        let w = rect.width
        let h = rect.height
        let horizonY = h * 0.28

        // 1. Sky Backdrop
        ctx.saveGState()
        let skyColors: [CGColor] = isDark
            ? [
                UIColor(red: 7/255, green: 11/255, blue: 20/255, alpha: 1).cgColor,
                UIColor(red: 14/255, green: 24/255, blue: 42/255, alpha: 1).cgColor
              ]
            : [
                UIColor(red: 214/255, green: 229/255, blue: 245/255, alpha: 1).cgColor,
                UIColor(red: 238/255, green: 244/255, blue: 250/255, alpha: 1).cgColor
              ]
        if let skyGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: skyColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(skyGrad, start: CGPoint(x: w * 0.5, y: 0), end: CGPoint(x: w * 0.5, y: horizonY), options: [])
        }
        ctx.restoreGState()

        // 2. Ground / Shoulder Backdrop
        ctx.saveGState()
        let groundColors: [CGColor] = isDark
            ? [
                UIColor(red: 11/255, green: 16/255, blue: 26/255, alpha: 1).cgColor,
                UIColor(red: 8/255, green: 11/255, blue: 18/255, alpha: 1).cgColor
              ]
            : [
                UIColor(red: 212/255, green: 221/255, blue: 230/255, alpha: 1).cgColor,
                UIColor(red: 194/255, green: 204/255, blue: 216/255, alpha: 1).cgColor
              ]
        if let gGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: groundColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gGrad, start: CGPoint(x: w * 0.5, y: horizonY), end: CGPoint(x: w * 0.5, y: h), options: [])
        }
        ctx.restoreGState()

        // 3. Ego-Centered Straight 3D Highway Geometry (ego lane ALWAYS centered & parallel in 2/3/4 lanes!)
        let centerX = w * 0.5
        let isMotorbike = (snap.navVehicleMode == .motorbike)
        let egoLaneIndex = isMotorbike ? (laneCount - 1) : (laneCount == 2 ? 0 : (laneCount / 2))
        let egoCenterSlot = CGFloat(egoLaneIndex) + 0.5
        let topLaneW = (w * 0.34) / 3.0
        let botLaneW = (w * 1.56) / 3.0

        func singleLaneWidth(at t: CGFloat) -> CGFloat {
            return topLaneW + (botLaneW - topLaneW) * t
        }
        func laneX(index: CGFloat, at t: CGFloat) -> CGFloat {
            let curveShift = displayCurvature * pow(1.0 - t, 2.0) * (w * 0.22)
            return centerX + curveShift + (index - egoCenterSlot) * singleLaneWidth(at: t)
        }
        func laneCenterX(lane: Int, at t: CGFloat) -> CGFloat {
            return laneX(index: CGFloat(lane) + 0.5, at: t)
        }

        let curveSteps = 14
        let roadPath = UIBezierPath()
        roadPath.move(to: CGPoint(x: laneX(index: 0, at: 0), y: horizonY))
        for s in 0...curveSteps {
            let t = CGFloat(s) / CGFloat(curveSteps)
            roadPath.addLine(to: CGPoint(x: laneX(index: CGFloat(laneCount), at: t), y: horizonY + (h - horizonY) * t))
        }
        for s in stride(from: curveSteps, through: 0, by: -1) {
            let t = CGFloat(s) / CGFloat(curveSteps)
            roadPath.addLine(to: CGPoint(x: laneX(index: 0, at: t), y: horizonY + (h - horizonY) * t))
        }
        roadPath.close()

        ctx.saveGState()
        ctx.addPath(roadPath.cgPath)
        ctx.clip()
        let asphaltColors: [CGColor] = isDark
            ? [
                UIColor(red: 24/255, green: 31/255, blue: 44/255, alpha: 1).cgColor,
                UIColor(red: 34/255, green: 42/255, blue: 58/255, alpha: 1).cgColor,
                UIColor(red: 20/255, green: 26/255, blue: 38/255, alpha: 1).cgColor
              ]
            : [
                UIColor(red: 92/255, green: 102/255, blue: 116/255, alpha: 1).cgColor,
                UIColor(red: 74/255, green: 84/255, blue: 98/255, alpha: 1).cgColor,
                UIColor(red: 60/255, green: 69/255, blue: 82/255, alpha: 1).cgColor
              ]
        if let roadGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: asphaltColors as CFArray, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(roadGrad, start: CGPoint(x: centerX, y: horizonY), end: CGPoint(x: centerX, y: h), options: [])
        }
        ctx.restoreGState()



        // 4. Glowing Recommended Lane Ribbon (curved to match live road geometry)
        let ribbonPath = UIBezierPath()
        ribbonPath.move(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex) + 0.05, at: 0.02), y: horizonY + (h - horizonY) * 0.02))
        for s in 0...curveSteps {
            let t = 0.02 + 0.98 * (CGFloat(s) / CGFloat(curveSteps))
            ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex + 1) - 0.05, at: t), y: horizonY + (h - horizonY) * t))
        }
        for s in stride(from: curveSteps, through: 0, by: -1) {
            let t = 0.02 + 0.98 * (CGFloat(s) / CGFloat(curveSteps))
            ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex) + 0.05, at: t), y: horizonY + (h - horizonY) * t))
        }
        ribbonPath.close()

        ctx.saveGState()
        ctx.addPath(ribbonPath.cgPath)
        ctx.clip()
        let glowBase = isDanger
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : (isMotorbike
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                : UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1))
        let ribbonColors: [CGColor] = [
            glowBase.withAlphaComponent(0.02).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.22 : 0.28).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.34 : 0.38).cgColor
        ]
        if let rGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: ribbonColors as CFArray, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(rGrad, start: CGPoint(x: centerX, y: horizonY), end: CGPoint(x: centerX, y: h), options: [])
        }
        ctx.restoreGState()

        // 5. Outer Solid Road Edge Lines (curved) + LDW Departure Glow
        ctx.saveGState()
        let edgeColor = isDark
            ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.65)
            : UIColor.white.withAlphaComponent(0.92)
        ctx.setStrokeColor(edgeColor.cgColor)
        ctx.setLineWidth(2.8)
        for edgeSlot in [CGFloat(0), CGFloat(laneCount)] {
            ctx.move(to: CGPoint(x: laneX(index: edgeSlot, at: 0), y: horizonY))
            for s in 1...curveSteps {
                let t = CGFloat(s) / CGFloat(curveSteps)
                ctx.addLine(to: CGPoint(x: laneX(index: edgeSlot, at: t), y: horizonY + (h - horizonY) * t))
            }
        }
        ctx.strokePath()

        // Lane Departure Warning (LDW) glowing edge highlight on ego lane boundary
        if snap.aiCameraActive && snap.ldwDirection != 0 {
            let ldwSlot: CGFloat = (snap.ldwDirection < 0) ? CGFloat(egoLaneIndex) : CGFloat(egoLaneIndex + 1)
            ctx.setStrokeColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.90).cgColor)
            ctx.setLineWidth(5.5)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: laneX(index: ldwSlot, at: 0.08), y: horizonY + (h - horizonY) * 0.08))
            for s in 1...curveSteps {
                let t = 0.08 + 0.92 * (CGFloat(s) / CGFloat(curveSteps))
                ctx.addLine(to: CGPoint(x: laneX(index: ldwSlot, at: t), y: horizonY + (h - horizonY) * t))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 6. Animated Perspective Dashed Lane Dividers
        ctx.saveGState()
        let dashCount = 10
        for laneIdx in 1..<laneCount {
            for i in 0..<dashCount {
                let raw0 = (CGFloat(i) + scrollPhase) / CGFloat(dashCount)
                let raw1 = raw0 + 0.46 / CGFloat(dashCount)
                let t0 = raw0 * raw0
                let t1 = min(1.0, raw1 * raw1)
                if t0 >= 1.0 || t1 <= 0.01 { continue }

                let y0 = horizonY + (h - horizonY) * t0
                let y1 = horizonY + (h - horizonY) * t1
                let x0 = laneX(index: CGFloat(laneIdx), at: t0)
                let x1 = laneX(index: CGFloat(laneIdx), at: t1)

                let lineW = max(1.2, 1.2 + t1 * 3.2)
                let alpha = min(0.92, 0.22 + t1 * 0.74)
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(lineW)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: x0, y: y0))
                ctx.addLine(to: CGPoint(x: x1, y: y1))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        // 7. Horizon Glow Mist
        ctx.saveGState()
        let mistColor = isDark
            ? UIColor(red: 14/255, green: 24/255, blue: 42/255, alpha: 1)
            : UIColor(red: 235/255, green: 242/255, blue: 249/255, alpha: 1)
        let mistColors: [CGColor] = [
            mistColor.withAlphaComponent(0.95).cgColor,
            mistColor.withAlphaComponent(0.0).cgColor
        ]
        if let mGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: mistColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(mGrad, start: CGPoint(x: centerX, y: horizonY - 4), end: CGPoint(x: centerX, y: horizonY + h * 0.12), options: [])
        }
        ctx.restoreGState()

        // 7A. 3D Perspective Roadside Street Name (auto-placed on wider outer shoulder, never inside lanes)
        let rawRoadName = snap.currentRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawRoadName.isEmpty {
            let displayRoad = rawRoadName.count > 28 ? String(rawRoadName.prefix(27)) + "…" : rawRoadName
            let leftMarginMid = laneX(index: 0, at: 0.50)
            let rightMarginMid = w - laneX(index: CGFloat(laneCount), at: 0.50)
            let useRightShoulder = (rightMarginMid >= leftMarginMid)

            // Offset cleanly outside the outer road edge line (never on the asphalt/lanes)
            let shoulderOffset: CGFloat = 0.17
            let shoulderSlot: CGFloat = useRightShoulder ? (CGFloat(laneCount) + shoulderOffset) : -shoulderOffset

            let pBottom = CGPoint(x: laneX(index: shoulderSlot, at: 1.0), y: h)
            let pTop = CGPoint(x: laneX(index: shoulderSlot, at: 0.0), y: horizonY)
            let rayDx = pTop.x - pBottom.x
            let rayDy = pTop.y - pBottom.y
            let rayLen = max(1.0, hypot(rayDx, rayDy))
            let rayAngle = atan2(rayDy, rayDx)

            // Measure base character widths with refined small typography
            let baseFont = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
            let baseRefLaneW = singleLaneWidth(at: 0.58)
            let chars = Array(displayRoad)
            let baseWidths: [CGFloat] = chars.map { ch in
                let s = String(ch) as NSString
                return max(3.6, s.size(withAttributes: [.font: baseFont]).width + 0.6)
            }
            let totalBaseW = baseWidths.reduce(0, +)

            // Fit nicely within foreground-to-midground band [tMin=0.18 .. tStart=0.58]
            let tStart: CGFloat = 0.58
            let maxSpanT: CGFloat = 0.40
            let estAvgScale: CGFloat = 0.78
            let estTotalT = (totalBaseW * estAvgScale) / rayLen
            let fitScale: CGFloat = estTotalT > maxSpanT ? max(0.68, maxSpanT / estTotalT) : 1.0

            let baseTextColor = isDark
                ? UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1)
                : UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1)
            let shadowColor = isDark
                ? UIColor.black.withAlphaComponent(0.55)
                : UIColor.white.withAlphaComponent(0.65)

            var curT = tStart
            for (idx, ch) in chars.enumerated() {
                let perspRatio = singleLaneWidth(at: curT) / max(1.0, baseRefLaneW)
                let charScale = perspRatio * fitScale
                let advPx = baseWidths[idx] * charScale * 0.92
                let charCenterT = curT - (advPx * 0.5) / rayLen
                if charCenterT < 0.14 { break }

                let cx = laneX(index: shoulderSlot, at: charCenterT)
                let cy = horizonY + (h - horizonY) * charCenterT

                // Skip if too close to horizontal screen edge
                if cx > 8 && cx < w - 8 {
                    let depthAlpha = max(0.22, min(0.72, (charCenterT - 0.12) / 0.46 * 0.72))
                    let sh = NSShadow()
                    sh.shadowColor = shadowColor.withAlphaComponent(depthAlpha * 0.7)
                    sh.shadowBlurRadius = 2.0
                    sh.shadowOffset = CGSize(width: 0, height: 1)

                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: baseFont,
                        .foregroundColor: baseTextColor.withAlphaComponent(depthAlpha),
                        .shadow: sh
                    ]
                    let s = String(ch) as NSString
                    let sz = s.size(withAttributes: attrs)

                    ctx.saveGState()
                    ctx.translateBy(x: cx, y: cy)
                    ctx.rotate(by: rayAngle)
                    // 3D ground-plane foreshortening aligned with ADAS camera pitch
                    ctx.scaleBy(x: charScale * 0.90, y: charScale * 0.74)
                    s.draw(at: CGPoint(x: -sz.width * 0.5, y: -sz.height * 0.5), withAttributes: attrs)
                    ctx.restoreGState()
                }

                curT -= advPx / rayLen
            }
        }

        // 7B. Ego-Lane-Only Minimum Safe Distance Guide Line (Dynamic by Speed, TT 38/2019)
        let safeDistM = SafeDistanceCalc.minSafeDistanceM(for: speedKmh > 0 ? speedKmh : snap.speedLimitKmh) ?? 35
        let safeNormDepth = max(0.08, min(0.84, CGFloat(safeDistM) / 70.0))
        let safeT = max(0.09, min(0.41, 0.44 - safeNormDepth * 0.40))
        let safeY = horizonY + (h - horizonY) * safeT
        let safeLeftX = laneX(index: CGFloat(egoLaneIndex) + 0.09, at: safeT)
        let safeRightX = laneX(index: CGFloat(egoLaneIndex + 1) - 0.09, at: safeT)

        let centerLeadCar = snap.aiCameraActive ? snap.detectedVehicles.first(where: { $0.laneOffset == 0 }) : nil
        let isTooClose = (centerLeadCar != nil) && ((centerLeadCar?.estimatedMeters ?? 999) < safeDistM) && (speedKmh >= 15)
        let isPreviewIdle = (speedKmh == 0)

        let barColor: UIColor = isTooClose
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.95)
            : (isPreviewIdle
                ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.72)
                : UIColor(red: 16/255, green: 214/255, blue: 185/255, alpha: 0.95))

        ctx.saveGState()
        // Subtle glow under bar strictly inside ego lane
        ctx.setStrokeColor(barColor.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(7.0)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: safeLeftX, y: safeY))
        ctx.addLine(to: CGPoint(x: safeRightX, y: safeY))
        ctx.strokePath()

        // Crisp main safe-distance horizontal bar + small end ticks inside ego lane only
        ctx.setStrokeColor(barColor.cgColor)
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)
        if isPreviewIdle {
            ctx.setLineDash(phase: 0, lengths: [6, 4])
        }
        ctx.move(to: CGPoint(x: safeLeftX, y: safeY))
        ctx.addLine(to: CGPoint(x: safeRightX, y: safeY))
        ctx.strokePath()

        ctx.setLineDash(phase: 0, lengths: [])
        let tickH: CGFloat = 5.0
        ctx.move(to: CGPoint(x: safeLeftX, y: safeY - tickH))
        ctx.addLine(to: CGPoint(x: safeLeftX, y: safeY + tickH))
        ctx.move(to: CGPoint(x: safeRightX, y: safeY - tickH))
        ctx.addLine(to: CGPoint(x: safeRightX, y: safeY + tickH))
        ctx.strokePath()

        // Clean borderless distance number directly above bar (no pill/box!)
        let safeText = "\(safeDistM)m"
        let safeFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        let textShadow = NSShadow()
        textShadow.shadowColor = UIColor.black.withAlphaComponent(0.65)
        textShadow.shadowBlurRadius = 3
        textShadow.shadowOffset = CGSize(width: 0, height: 1)
        let safeAttr: [NSAttributedString.Key: Any] = [
            .font: safeFont,
            .foregroundColor: isTooClose ? UIColor(red: 252/255, green: 165/255, blue: 165/255, alpha: 1) : UIColor.white,
            .shadow: textShadow
        ]
        let safeSz = (safeText as NSString).size(withAttributes: safeAttr)
        let leadT: CGFloat? = centerLeadCar.map { max(0.10, min(0.40, 0.44 - $0.normalizedDepth * 0.40)) }
        let nearLead = leadT.map { abs($0 - safeT) < 0.065 } ?? false
        let textCenterX = nearLead ? (safeRightX - safeSz.width * 0.5 - 2) : ((safeLeftX + safeRightX) * 0.5)
        (safeText as NSString).draw(
            in: CGRect(x: textCenterX - safeSz.width * 0.5, y: safeY - safeSz.height - 5, width: safeSz.width, height: safeSz.height),
            withAttributes: safeAttr
        )
        ctx.restoreGState()

        // 8. True-Aspect-Ratio Compact Ego Car (fits completely INSIDE lane with wide margins!)
        let egoT: CGFloat = 0.56
        let egoY = horizonY + (h - horizonY) * egoT
        let egoCenterX = laneCenterX(lane: egoLaneIndex, at: egoT)
        let egoLaneW = singleLaneWidth(at: egoT)
        let egoAspect: CGFloat = egoCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
        let egoW = min(egoLaneW * 0.48, 86)
        let egoH = egoW * egoAspect

        if isDark {
            ctx.saveGState()
            let beamColors: [CGColor] = [
                UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.22).cgColor,
                UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.0).cgColor
            ]
            if let bGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: beamColors as CFArray, locations: [0, 1]) {
                let beamCenter = CGPoint(x: egoCenterX, y: egoY - egoH * 0.55)
                ctx.drawRadialGradient(
                    bGrad,
                    startCenter: beamCenter,
                    startRadius: 5,
                    endCenter: CGPoint(x: egoCenterX, y: egoY - egoH * 1.15),
                    endRadius: egoLaneW * 1.15,
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // 9. Real AI-Detected Vehicles (Silky 60fps fade/glide, upright inside lane, zero text clutter)
        if !renderVehicles.isEmpty {
            let leadAspect: CGFloat = leadCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
            let sortedCars = renderVehicles.values.sorted { $0.displayDepth > $1.displayDepth }
            for car in sortedCars {
                let continuousLane = CGFloat(egoLaneIndex) + car.displayLaneOffset
                guard continuousLane >= -0.35 && continuousLane <= CGFloat(laneCount) - 0.65 else { continue }
                guard car.alpha > 0.02 else { continue }

                let t = max(0.09, min(0.41, 0.44 - car.displayDepth * 0.40))
                let carY = horizonY + (h - horizonY) * t
                let carX = laneX(index: continuousLane + 0.5, at: t)
                let laneW = singleLaneWidth(at: t)

                // Upright 3D icons centered cleanly INSIDE their lane (no awkward 2D sideways tilt!)
                let baseCarW = min(laneW * 0.45, 66)
                let localW: CGFloat
                let localH: CGFloat
                switch car.vehicleType {
                case .car:
                    localW = baseCarW
                    localH = localW * leadAspect
                case .motorbike, .bicycle:
                    localW = max(14, baseCarW * 0.44)
                    localH = localW * 1.42
                case .truck:
                    localW = min(laneW * 0.54, 78)
                    localH = localW * 1.32
                case .bus:
                    localW = min(laneW * 0.56, 80)
                    localH = localW * 1.38
                }
                let carRect = CGRect(x: carX - localW * 0.5, y: carY - localH * 0.5, width: localW, height: localH)

                ctx.saveGState()
                ctx.setAlpha(car.alpha)
                switch car.vehicleType {
                case .car:
                    drawVehicleShadow(ctx: ctx, rect: carRect, alpha: 0.32)
                    if let img = leadCarImage {
                        img.draw(in: carRect)
                    }
                case .motorbike, .bicycle:
                    drawVehicleShadow(ctx: ctx, rect: carRect, alpha: 0.30)
                    draw3DMotorbike(ctx: ctx, rect: carRect, isBicycle: car.vehicleType == .bicycle)
                case .truck:
                    drawVehicleShadow(ctx: ctx, rect: carRect, alpha: 0.38)
                    draw3DTruck(ctx: ctx, rect: carRect)
                case .bus:
                    drawVehicleShadow(ctx: ctx, rect: carRect, alpha: 0.38)
                    draw3DBus(ctx: ctx, rect: carRect)
                }
                if car.isBraking {
                    drawBrakeLightGlow(ctx: ctx, rect: carRect, kind: car.vehicleType)
                }
                ctx.restoreGState()
            }
        }

        // 10. Studio 3D Ego Sedan Sprite (True aspect ratio, compact inside lane)
        let egoRect = CGRect(x: egoCenterX - egoW * 0.5, y: egoY - egoH * 0.5, width: egoW, height: egoH)
        ctx.saveGState()
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.42).cgColor)
        ctx.fillEllipse(in: CGRect(x: egoRect.minX + egoW * 0.12, y: egoRect.maxY - egoH * 0.14, width: egoW * 0.76, height: egoH * 0.16))
        ctx.restoreGState()

        if let egoImg = egoCarImage {
            egoImg.draw(in: egoRect)
        }

        // 11. Compact AI Traffic Light / Vietnam Sign Alert Pill (appears only when active)
        if snap.aiCameraActive {
            var alertLabel: String? = nil
            var alertTint = UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 1)
            if snap.fcwWarning {
                if let ttc = snap.leadTtcSeconds {
                    alertLabel = String(format: "Cảnh báo va chạm • %.1fs", ttc)
                } else {
                    alertLabel = "Cảnh báo va chạm!"
                }
                alertTint = UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1)
            } else if snap.pedestrianWarning {
                alertLabel = "Người đi bộ phía trước!"
                alertTint = UIColor(red: 234/255, green: 88/255, blue: 12/255, alpha: 1)
            } else if let fatigueTxt = snap.fatigueWarningText {
                alertLabel = fatigueTxt
                alertTint = UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
            } else if let tl = snap.aiTrafficLightState, tl == "Đỏ" {
                alertLabel = "Đèn đỏ phía trước"
                alertTint = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            } else if snap.leadVehicleBraking {
                alertLabel = "Xe trước đang phanh"
                alertTint = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            } else if snap.fvsaLeadDeparted {
                alertLabel = "Xe trước đã đi"
                alertTint = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
            } else if let tl = snap.aiTrafficLightState {
                alertLabel = "Đèn \(tl)"
                if tl == "Vàng" { alertTint = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1) }
                else { alertTint = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1) }
            } else if let signTxt = snap.aiSignAlertText {
                alertLabel = signTxt
                if snap.aiSignAlertCategory == 2 || signTxt.contains("STOP") || signTxt.hasPrefix("Cấm") {
                    alertTint = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
                } else if snap.aiSignAlertCategory == 1 {
                    alertTint = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
                } else {
                    alertTint = UIColor(red: 37/255, green: 99/255, blue: 235/255, alpha: 1)
                }
            }
            if let text = alertLabel {
                let font = UIFont.systemFont(ofSize: 12, weight: .bold)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
                let sz = (text as NSString).size(withAttributes: attrs)
                let pillW = sz.width + 26
                let pillH: CGFloat = 26
                let pillRect = CGRect(x: centerX - pillW * 0.5, y: max(96, horizonY - 40), width: pillW, height: pillH)
                ctx.saveGState()
                ctx.setFillColor(alertTint.withAlphaComponent(0.92).cgColor)
                ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5).cgPath)
                ctx.fillPath()
                (text as NSString).draw(
                    in: CGRect(x: pillRect.midX - sz.width * 0.5, y: pillRect.midY - sz.height * 0.5, width: sz.width, height: sz.height),
                    withAttributes: attrs
                )
                ctx.restoreGState()
            }
        }
    }

    /// Vivid twin red brake-light bloom + soft asphalt reflection on braking 3D lead vehicle
    private func drawBrakeLightGlow(ctx: CGContext, rect: CGRect, kind: DetectedVehicleType) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height
        let glowColors: [CGColor] = [
            UIColor(red: 255/255, green: 45/255, blue: 45/255, alpha: 0.95).cgColor,
            UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.45).cgColor,
            UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.0).cgColor
        ]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors as CFArray, locations: [0.0, 0.45, 1.0]) else {
            ctx.restoreGState()
            return
        }
        let lampY: CGFloat = (kind == .car) ? (rect.minY + h * 0.68) : (rect.maxY - h * 0.16)
        let radius = max(7.0, w * 0.22)
        if kind == .motorbike || kind == .bicycle {
            let center = CGPoint(x: rect.midX, y: lampY)
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 1, endCenter: center, endRadius: radius * 0.9, options: [])
        } else {
            let leftPt = CGPoint(x: rect.minX + w * 0.20, y: lampY)
            let rightPt = CGPoint(x: rect.maxX - w * 0.20, y: lampY)
            ctx.drawRadialGradient(grad, startCenter: leftPt, startRadius: 1, endCenter: leftPt, endRadius: radius, options: [])
            ctx.drawRadialGradient(grad, startCenter: rightPt, startRadius: 1, endCenter: rightPt, endRadius: radius, options: [])
        }
        ctx.restoreGState()
    }

    private func vehicleTagColor(for type: DetectedVehicleType, isDanger: Bool) -> UIColor {
        if isDanger { return UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1) }
        switch type {
        case .car: return UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 1)
        case .motorbike: return UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 1)
        case .truck: return UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
        case .bus: return UIColor(red: 192/255, green: 132/255, blue: 252/255, alpha: 1)
        case .bicycle: return UIColor(red: 45/255, green: 212/255, blue: 191/255, alpha: 1)
        }
    }

    private func drawVehicleShadow(ctx: CGContext, rect: CGRect, alpha: CGFloat) {
        ctx.saveGState()
        ctx.setFillColor(UIColor.black.withAlphaComponent(alpha).cgColor)
        ctx.fillEllipse(in: CGRect(
            x: rect.minX + rect.width * 0.12,
            y: rect.maxY - rect.height * 0.14,
            width: rect.width * 0.76,
            height: rect.height * 0.16
        ))
        ctx.restoreGState()
    }

    /// 3D rear-perspective Motorbike + Rider silhouette
    private func draw3DMotorbike(ctx: CGContext, rect: CGRect, isBicycle: Bool) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height
        let cx = rect.midX

        // Rear tire
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1).cgColor)
        let tireRect = CGRect(x: cx - w * 0.14, y: rect.maxY - h * 0.34, width: w * 0.28, height: h * 0.30)
        ctx.addPath(UIBezierPath(roundedRect: tireRect, cornerRadius: w * 0.10).cgPath)
        ctx.fillPath()

        // Bike rear body / fairing
        let bodyColor = isBicycle
            ? UIColor(red: 20/255, green: 184/255, blue: 166/255, alpha: 1)
            : UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
        ctx.setFillColor(bodyColor.cgColor)
        let fairingRect = CGRect(x: cx - w * 0.28, y: rect.minY + h * 0.42, width: w * 0.56, height: h * 0.32)
        ctx.addPath(UIBezierPath(roundedRect: fairingRect, cornerRadius: w * 0.18).cgPath)
        ctx.fillPath()

        // Handlebars
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1).cgColor)
        ctx.setLineWidth(max(1.5, w * 0.08))
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: rect.minX + w * 0.06, y: rect.minY + h * 0.34))
        ctx.addLine(to: CGPoint(x: rect.maxX - w * 0.06, y: rect.minY + h * 0.34))
        ctx.strokePath()

        // Rider torso
        ctx.setFillColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1).cgColor)
        let torsoRect = CGRect(x: cx - w * 0.30, y: rect.minY + h * 0.22, width: w * 0.60, height: h * 0.30)
        ctx.addPath(UIBezierPath(roundedRect: torsoRect, cornerRadius: w * 0.22).cgPath)
        ctx.fillPath()

        // Rider helmet (crisp glossy light sphere)
        ctx.setFillColor(UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1).cgColor)
        let helmD = w * 0.42
        ctx.fillEllipse(in: CGRect(x: cx - helmD * 0.5, y: rect.minY + h * 0.04, width: helmD, height: helmD))

        // Glowing red rear taillight
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1).cgColor)
        let tailRect = CGRect(x: cx - w * 0.14, y: rect.minY + h * 0.60, width: w * 0.28, height: max(2.5, h * 0.07))
        ctx.addPath(UIBezierPath(roundedRect: tailRect, cornerRadius: 1.5).cgPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// 3D rear-perspective Box / Cargo Truck
    private func draw3DTruck(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height

        // Lower chassis & dual rear tires
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1).cgColor)
        let wheelW = w * 0.17
        let wheelH = h * 0.18
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.08 - wheelW, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.fillPath()

        // 3D top roof bevel (perspective foreshortened)
        let roofPath = UIBezierPath()
        roofPath.move(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.10, y: rect.minY))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.04, y: rect.minY + h * 0.18))
        roofPath.addLine(to: CGPoint(x: rect.minX + w * 0.04, y: rect.minY + h * 0.18))
        roofPath.close()
        ctx.setFillColor(UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1).cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()

        // Main cargo box rear face (metallic silver-white with amber accent stripe)
        let cargoRect = CGRect(x: rect.minX + w * 0.04, y: rect.minY + h * 0.17, width: w * 0.92, height: h * 0.64)
        ctx.setFillColor(UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: cargoRect, cornerRadius: 4).cgPath)
        ctx.fillPath()

        // Center cargo door seam
        ctx.setStrokeColor(UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.7).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: rect.midX, y: cargoRect.minY + 3))
        ctx.addLine(to: CGPoint(x: rect.midX, y: cargoRect.maxY - 3))
        ctx.strokePath()

        // Amber reflective safety strip across rear cargo doors
        ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.92).cgColor)
        ctx.fill(CGRect(x: cargoRect.minX + 3, y: cargoRect.maxY - h * 0.09, width: cargoRect.width - 6, height: max(2.5, h * 0.05)))

        // Dark rear bumper + twin red taillights
        let bumperRect = CGRect(x: rect.minX + w * 0.06, y: cargoRect.maxY, width: w * 0.88, height: h * 0.10)
        ctx.setFillColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bumperRect, cornerRadius: 2).cgPath)
        ctx.fillPath()

        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1).cgColor)
        let tlW = w * 0.16
        let tlH = max(2.5, h * 0.055)
        ctx.fill(CGRect(x: bumperRect.minX + 3, y: bumperRect.midY - tlH * 0.5, width: tlW, height: tlH))
        ctx.fill(CGRect(x: bumperRect.maxX - 3 - tlW, y: bumperRect.midY - tlH * 0.5, width: tlW, height: tlH))
        ctx.restoreGState()
    }

    /// 3D rear-perspective Passenger Bus / Coach
    private func draw3DBus(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height

        // Tires
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1).cgColor)
        let wheelW = w * 0.16
        let wheelH = h * 0.14
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.08 - wheelW, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.fillPath()

        // 3D coach roof + A/C pod
        let roofPath = UIBezierPath()
        roofPath.move(to: CGPoint(x: rect.minX + w * 0.12, y: rect.minY))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.12, y: rect.minY))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.04, y: rect.minY + h * 0.22))
        roofPath.addLine(to: CGPoint(x: rect.minX + w * 0.04, y: rect.minY + h * 0.22))
        roofPath.close()
        ctx.setFillColor(UIColor(red: 233/255, green: 213/255, blue: 255/255, alpha: 1).cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()

        // Roof A/C unit
        ctx.setFillColor(UIColor(red: 192/255, green: 132/255, blue: 252/255, alpha: 0.95).cgColor)
        let acRect = CGRect(x: rect.midX - w * 0.22, y: rect.minY + h * 0.04, width: w * 0.44, height: h * 0.10)
        ctx.addPath(UIBezierPath(roundedRect: acRect, cornerRadius: 3).cgPath)
        ctx.fillPath()

        // Main bus rear body
        let bodyRect = CGRect(x: rect.minX + w * 0.04, y: rect.minY + h * 0.20, width: w * 0.92, height: h * 0.70)
        ctx.setFillColor(UIColor(red: 216/255, green: 180/255, blue: 254/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bodyRect, cornerRadius: 5).cgPath)
        ctx.fillPath()

        // Dark panoramic rear windshield
        let glassRect = CGRect(x: bodyRect.minX + w * 0.08, y: bodyRect.minY + h * 0.06, width: bodyRect.width - w * 0.16, height: bodyRect.height * 0.40)
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.92).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: glassRect, cornerRadius: 3).cgPath)
        ctx.fillPath()

        // Twin wide coach taillights
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1).cgColor)
        let tlW = w * 0.20
        let tlH = max(3.0, h * 0.06)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: bodyRect.minX + 4, y: bodyRect.maxY - h * 0.14, width: tlW, height: tlH), cornerRadius: 1.5).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: bodyRect.maxX - 4 - tlW, y: bodyRect.maxY - h * 0.14, width: tlW, height: tlH), cornerRadius: 1.5).cgPath)
        ctx.fillPath()
        ctx.restoreGState()
    }
}
