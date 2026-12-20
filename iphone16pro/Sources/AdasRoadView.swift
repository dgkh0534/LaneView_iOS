import UIKit

/// LaneView 3D Straight Highway ADAS View for iPhone 16 Pro (ProMotion 60/120Hz).
/// Straight 3D perspective road (no curving, no car tilting), studio 3D sedan sprites,
/// glowing recommended lane, live GPS speed & Vietnam minimum safe distance bracket.
final class AdasRoadView: UIView {

    var laneCount: Int = 3 {
        didSet {
            laneCount = max(2, min(5, laneCount))
            setNeedsDisplay()
        }
    }

    var showLeadVehicle: Bool = true {
        didSet { setNeedsDisplay() }
    }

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
            self?.setNeedsDisplay()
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
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }
        let dt = min(0.05, max(0, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp

        let speedKmh = CGFloat(TelemetryStore.shared.snapshot.speedKmh ?? 0)
        if speedKmh > 0.5 {
            // Smooth forward scroll strictly proportional to real live GPS speed
            let speedFactor = max(0.35, speedKmh / 24.0)
            scrollPhase = (scrollPhase + CGFloat(dt) * speedFactor).truncatingRemainder(dividingBy: 1.0)
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 20, rect.height > 20 else { return }

        let isDark = (traitCollection.userInterfaceStyle == .dark)
        let snap = TelemetryStore.shared.snapshot
        let speedKmh = snap.speedKmh ?? 0
        let speedLimit = snap.speedLimitKmh
        let isOverspeed = speedKmh > speedLimit && speedKmh > 0
        let minSafeM = SafeDistanceCalc.minSafeDistanceM(for: snap.speedKmh) ?? 10

        let w = rect.width
        let h = rect.height
        let horizonY = h * 0.34

        // 1. Sky / Cockpit Backdrop Gradient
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

        // 2. Ground / Shoulder Backdrop below Horizon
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

        // 3. Straight 3D Perspective Highway Geometry (NO curving)
        let topHalfW = w * 0.14
        let botHalfW = w * 0.62
        let centerX = w * 0.5

        let roadPath = UIBezierPath()
        roadPath.move(to: CGPoint(x: centerX - topHalfW, y: horizonY))
        roadPath.addLine(to: CGPoint(x: centerX + topHalfW, y: horizonY))
        roadPath.addLine(to: CGPoint(x: centerX + botHalfW, y: h))
        roadPath.addLine(to: CGPoint(x: centerX - botHalfW, y: h))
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

        // Helper for lane X at normalized depth t in [0, 1] (0 = horizon, 1 = bottom)
        func roadHalfWidth(at t: CGFloat) -> CGFloat {
            return topHalfW + (botHalfW - topHalfW) * t
        }
        func laneX(index: CGFloat, at t: CGFloat) -> CGFloat {
            let hw = roadHalfWidth(at: t)
            let frac = (index / CGFloat(laneCount)) * 2.0 - 1.0
            return centerX + hw * frac
        }

        // 4. Glowing Recommended Center Lane Ribbon
        let recLane = laneCount / 2
        let ribbonPath = UIBezierPath()
        ribbonPath.move(to: CGPoint(x: laneX(index: CGFloat(recLane) + 0.08, at: 0.02), y: horizonY + (h - horizonY) * 0.02))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(recLane + 1) - 0.08, at: 0.02), y: horizonY + (h - horizonY) * 0.02))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(recLane + 1) - 0.08, at: 1.0), y: h))
        ribbonPath.addLine(to: CGPoint(x: laneX(index: CGFloat(recLane) + 0.08, at: 1.0), y: h))
        ribbonPath.close()

        ctx.saveGState()
        ctx.addPath(ribbonPath.cgPath)
        ctx.clip()
        let glowBase = isOverspeed
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : UIColor(red: 16/255, green: 214/255, blue: 185/255, alpha: 1)
        let ribbonColors: [CGColor] = [
            glowBase.withAlphaComponent(0.02).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.24 : 0.30).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.38 : 0.42).cgColor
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
        ctx.setLineWidth(3.0)
        ctx.move(to: CGPoint(x: centerX - topHalfW, y: horizonY))
        ctx.addLine(to: CGPoint(x: centerX - botHalfW, y: h))
        ctx.move(to: CGPoint(x: centerX + topHalfW, y: horizonY))
        ctx.addLine(to: CGPoint(x: centerX + botHalfW, y: h))
        ctx.strokePath()
        ctx.restoreGState()

        // 6. Animated Perspective Dashed Lane Dividers
        ctx.saveGState()
        let dashCount = 10
        for laneIdx in 1..<laneCount {
            for i in 0..<dashCount {
                let raw0 = (CGFloat(i) + scrollPhase) / CGFloat(dashCount)
                let raw1 = raw0 + 0.48 / CGFloat(dashCount)
                let t0 = raw0 * raw0
                let t1 = min(1.0, raw1 * raw1)
                if t0 >= 1.0 || t1 <= 0.01 { continue }

                let y0 = horizonY + (h - horizonY) * t0
                let y1 = horizonY + (h - horizonY) * t1
                let x0 = laneX(index: CGFloat(laneIdx), at: t0)
                let x1 = laneX(index: CGFloat(laneIdx), at: t1)

                let lineW = max(1.2, 1.2 + t1 * 3.8)
                let alpha = min(0.92, 0.20 + t1 * 0.78)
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

        // 8. Soft Elliptical Headlight Beam (Night / Dark Mode)
        let egoCenterY = h * 0.72
        if isDark {
            ctx.saveGState()
            let beamColors: [CGColor] = [
                UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.24).cgColor,
                UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.0).cgColor
            ]
            if let bGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: beamColors as CFArray, locations: [0, 1]) {
                let beamCenter = CGPoint(x: centerX, y: egoCenterY - h * 0.08)
                ctx.drawRadialGradient(
                    bGrad,
                    startCenter: beamCenter,
                    startRadius: 8,
                    endCenter: CGPoint(x: centerX, y: egoCenterY - h * 0.17),
                    endRadius: w * 0.34,
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // 9. Lead Vehicle + Minimum Safe Distance Laser Bracket
        if showLeadVehicle {
            let leadY = horizonY + (h - horizonY) * 0.25
            let leadW = min(w * 0.24, 112)
            let leadH = leadW * 0.72
            let leadRect = CGRect(x: centerX - leadW * 0.5, y: leadY - leadH * 0.5, width: leadW, height: leadH)

            // Ground shadow
            ctx.saveGState()
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.32).cgColor)
            ctx.fillEllipse(in: CGRect(x: leadRect.minX + leadW * 0.12, y: leadRect.maxY - leadH * 0.18, width: leadW * 0.76, height: leadH * 0.22))
            ctx.restoreGState()

            if let img = leadCarImage {
                img.draw(in: leadRect)
            }

            // Laser bracket line between lead car and ego car
            let bracketY = leadRect.maxY + 12
            let bracketW = leadW * 0.92
            let bracketColor = isOverspeed
                ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.92)
                : UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.92)

            ctx.saveGState()
            ctx.setStrokeColor(bracketColor.cgColor)
            ctx.setLineWidth(2.4)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: centerX - bracketW * 0.5, y: bracketY - 5))
            ctx.addLine(to: CGPoint(x: centerX - bracketW * 0.5, y: bracketY))
            ctx.addLine(to: CGPoint(x: centerX + bracketW * 0.5, y: bracketY))
            ctx.addLine(to: CGPoint(x: centerX + bracketW * 0.5, y: bracketY - 5))
            ctx.strokePath()
            ctx.restoreGState()

            // Safe distance badge pill on road
            let badgeText = "Tối thiểu \(minSafeM) m"
            let badgeFont = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
            let badgeAttr: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: UIColor.white]
            let txtSize = (badgeText as NSString).size(withAttributes: badgeAttr)
            let pillRect = CGRect(
                x: centerX - (txtSize.width + 20) * 0.5,
                y: bracketY + 8,
                width: txtSize.width + 20,
                height: txtSize.height + 10
            )
            ctx.saveGState()
            let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: pillRect.height * 0.5)
            ctx.setFillColor(UIColor(red: 12/255, green: 18/255, blue: 28/255, alpha: 0.85).cgColor)
            ctx.addPath(pillPath.cgPath)
            ctx.fillPath()
            ctx.setStrokeColor(bracketColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(pillPath.cgPath)
            ctx.strokePath()
            ctx.restoreGState()

            (badgeText as NSString).draw(
                in: CGRect(x: pillRect.minX + 10, y: pillRect.minY + 5, width: txtSize.width, height: txtSize.height),
                withAttributes: badgeAttr
            )
        }

        // 10. Studio 3D Ego Sedan Sprite (Bottom Center, Straight)
        let egoW = min(w * 0.44, 200)
        let egoH = egoW * 0.74
        let egoRect = CGRect(x: centerX - egoW * 0.5, y: egoCenterY - egoH * 0.5, width: egoW, height: egoH)

        ctx.saveGState()
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.45).cgColor)
        ctx.fillEllipse(in: CGRect(x: egoRect.minX + egoW * 0.08, y: egoRect.maxY - egoH * 0.22, width: egoW * 0.84, height: egoH * 0.24))
        ctx.restoreGState()

        if let egoImg = egoCarImage {
            egoImg.draw(in: egoRect)
        }
    }
}
