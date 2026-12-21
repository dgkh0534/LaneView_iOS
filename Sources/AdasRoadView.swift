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
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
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

        let speedKmh = CGFloat(TelemetryStore.shared.snapshot.speedKmh ?? 0)
        if speedKmh > 0.5 {
            let speedFactor = max(0.35, speedKmh / 24.0)
            scrollPhase = (scrollPhase + CGFloat(dt) * speedFactor).truncatingRemainder(dividingBy: 1.0)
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
            return centerX + (index - egoCenterSlot) * singleLaneWidth(at: t)
        }
        func laneCenterX(lane: Int, at t: CGFloat) -> CGFloat {
            return laneX(index: CGFloat(lane) + 0.5, at: t)
        }

        let roadPath = UIBezierPath()
        roadPath.move(to: CGPoint(x: laneX(index: 0, at: 0), y: horizonY))
        roadPath.addLine(to: CGPoint(x: laneX(index: CGFloat(laneCount), at: 0), y: horizonY))
        roadPath.addLine(to: CGPoint(x: laneX(index: CGFloat(laneCount), at: 1), y: h))
        roadPath.addLine(to: CGPoint(x: laneX(index: 0, at: 1), y: h))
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



        // 4. Glowing Recommended Lane Ribbon
        let ribbonPath = UIBezierPath()
        ribbonPath.move(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex) + 0.05, at: 0.02), y: horizonY + (h - horizonY) * 0.02))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex + 1) - 0.05, at: 0.02), y: horizonY + (h - horizonY) * 0.02))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex + 1) - 0.05, at: 1.0), y: h))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(egoLaneIndex) + 0.05, at: 1.0), y: h))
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

        // 5. Outer Solid Road Edge Lines
        ctx.saveGState()
        let edgeColor = isDark
            ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.65)
            : UIColor.white.withAlphaComponent(0.92)
        ctx.setStrokeColor(edgeColor.cgColor)
        ctx.setLineWidth(2.8)
        ctx.move(to: CGPoint(x: laneX(index: 0, at: 0), y: horizonY))
        ctx.addLine(to: CGPoint(x: laneX(index: 0, at: 1), y: h))
        ctx.move(to: CGPoint(x: laneX(index: CGFloat(laneCount), at: 0), y: horizonY))
        ctx.addLine(to: CGPoint(x: laneX(index: CGFloat(laneCount), at: 1), y: h))
        ctx.strokePath()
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

        // 9. Real AI-Detected Vehicles (True native aspect ratio, compact inside their lane)
        if snap.aiCameraActive {
            let leadAspect: CGFloat = leadCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
            let sortedCars = snap.detectedVehicles.sorted { $0.normalizedDepth > $1.normalizedDepth }
            for car in sortedCars {
                let targetLane = max(0, min(laneCount - 1, egoLaneIndex + car.laneOffset))
                let t = max(0.10, min(0.40, 0.44 - car.normalizedDepth * 0.40))
                let carY = horizonY + (h - horizonY) * t
                let carX = laneCenterX(lane: targetLane, at: t)
                let carW = min(singleLaneWidth(at: t) * 0.46, 68)
                let carH = carW * leadAspect
                let carRect = CGRect(x: carX - carW * 0.5, y: carY - carH * 0.5, width: carW, height: carH)

                ctx.saveGState()
                ctx.setFillColor(UIColor.black.withAlphaComponent(0.32).cgColor)
                ctx.fillEllipse(in: CGRect(x: carRect.minX + carW * 0.14, y: carRect.maxY - carH * 0.14, width: carW * 0.72, height: carH * 0.16))
                ctx.restoreGState()

                if let img = leadCarImage {
                    img.draw(in: carRect)
                }

                if car.laneOffset == 0 {
                    let tag = "\(car.estimatedMeters)m"
                    let tagFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
                    let tagColor = snap.fcwWarning ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1) : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 1)
                    let attr: [NSAttributedString.Key: Any] = [.font: tagFont, .foregroundColor: tagColor]
                    let sz = (tag as NSString).size(withAttributes: attr)
                    (tag as NSString).draw(in: CGRect(x: carX - sz.width * 0.5, y: carRect.minY - sz.height - 4, width: sz.width, height: sz.height), withAttributes: attr)
                }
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
    }
}
