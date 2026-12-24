import UIKit

/// LaneView 3D Straight Highway ADAS View for iPhone 16 Pro (Adaptive ProMotion 60Hz).
/// - Uses true native image aspect ratio (zero squashing!)
/// - Viewport-aware framing so Ego Car, lead cars & alert pills NEVER clip behind sheets or banners
/// - Live headway distance corridor + peripheral danger edge vignette + HUD mirror OLED mode
final class AdasRoadView: UIView {

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var lastThermalCheck: CFTimeInterval = 0
    private var scrollPhase: CGFloat = 0
    private var pulsePhase: CGFloat = 0
    private var telemetryDirty: Bool = true
    private var observer: NSObjectProtocol?

    private let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private let roadNameBaseFont = UIFont.systemFont(ofSize: 12.5, weight: .semibold)
    private let safeDistFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
    private let alertPillFont = UIFont.systemFont(ofSize: 12.5, weight: .bold)
    private let headwayBadgeFont = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .heavy)

    private let egoCarImage: UIImage? = UIImage(named: "universal_ego_3d")
    private let leadCarImage: UIImage? = UIImage(named: "lead_sedan_3d")

    /// Dynamic insets supplied by PhoneViewController (top = guidance/header, bottom = bottomSheet)
    /// so horizon, lead cars, ego car & alerts ALWAYS frame inside the unobstructed viewport.
    var viewportInsets: UIEdgeInsets = .zero {
        didSet {
            if abs(viewportInsets.top - oldValue.top) > 0.5 ||
               abs(viewportInsets.bottom - oldValue.bottom) > 0.5 {
                telemetryDirty = true
                if !isHidden { setNeedsDisplay() }
            }
        }
    }

    /// Pure OLED black high-contrast theme for windshield reflection HUD mode.
    var isHudMirrorMode: Bool = false {
        didSet {
            guard isHudMirrorMode != oldValue else { return }
            telemetryDirty = true
            if !isHidden { setNeedsDisplay() }
        }
    }

    /// Smooth 60fps interpolated 3D vehicle state (glides lanes/depth + silky fade-in/out)
    private struct RenderVehicle {
        let id: Int
        var vehicleType: DetectedVehicleType
        var discreteLane: Int
        var displayLaneOffset: CGFloat
        var targetLaneOffset: CGFloat
        var displayDepth: CGFloat
        var targetDepth: CGFloat
        var alpha: CGFloat
        var isActive: Bool
        var isBraking: Bool
    }
    private var renderVehicles: [Int: RenderVehicle] = [:]

    /// Fixed-pole 3D roadside Vietnamese traffic sign state (alpha fade only — zero sliding movement)
    private struct RenderSign {
        let id: String
        var kind: VnSignVisualKind
        var label: String
        var side: Int
        var alpha: CGFloat
        var isActive: Bool
    }
    private var renderSigns: [String: RenderSign] = [:]
    private var displayCurvature: CGFloat = 0.0
    private var displayLeadLineT: CGFloat = 0.0
    private var hasLeadLineT: Bool = false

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
            self.telemetryDirty = true
            if self.displayLink == nil {
                self.setNeedsDisplay()
            }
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
        lastThermalCheck = 0
        telemetryDirty = true
        let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
        updatePreferredFrameRate(for: link)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func updatePreferredFrameRate(for link: CADisplayLink) {
        let thermal = ProcessInfo.processInfo.thermalState
        let cool = AppTheme.coolThermalMode
        switch thermal {
        case .critical:
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
        case .serious:
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 24, preferred: 24)
        case .fair:
            link.preferredFrameRateRange = cool
                ? CAFrameRateRange(minimum: 24, maximum: 36, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: 48, preferred: 45)
        default:
            link.preferredFrameRateRange = cool
                ? CAFrameRateRange(minimum: 30, maximum: 48, preferred: 45)
                : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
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
            lastThermalCheck = link.timestamp
            return
        }
        let dt = min(0.05, max(0, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp

        if link.timestamp - lastThermalCheck >= 2.5 {
            lastThermalCheck = link.timestamp
            updatePreferredFrameRate(for: link)
        }

        let snap = TelemetryStore.shared.snapshot
        var needsRedraw = telemetryDirty
        telemetryDirty = false

        let speedKmh = CGFloat(snap.speedKmh ?? 0)
        if speedKmh > 0.5 {
            let speedFactor = max(0.35, speedKmh / 24.0)
            scrollPhase = (scrollPhase + CGFloat(dt) * speedFactor).truncatingRemainder(dividingBy: 1.0)
            needsRedraw = true
        }

        let hasActiveHazard = snap.fcwWarning || snap.pedestrianWarning || snap.leadVehicleBraking || (snap.aiCameraActive && snap.ldwDirection != 0)
        if hasActiveHazard {
            pulsePhase = (pulsePhase + CGFloat(dt) * 4.5).truncatingRemainder(dividingBy: .pi * 2.0)
            needsRedraw = true
        } else if pulsePhase != 0 {
            pulsePhase = 0
            needsRedraw = true
        }

        // Sync & smoothly interpolate AI vehicles at 60fps (fade-in, glide across continuous lanes, fade-out)
        if snap.aiCameraActive {
            let activeIds = Set(snap.detectedVehicles.map { $0.id })
            for car in snap.detectedVehicles {
                let rawSway = car.continuousLaneOffset - CGFloat(car.laneOffset)
                let clampedSway = max(-0.15, min(0.15, rawSway))
                let magneticTarget = CGFloat(car.laneOffset) + clampedSway
                if var rv = renderVehicles[car.id] {
                    rv.vehicleType = car.vehicleType
                    rv.discreteLane = car.laneOffset
                    rv.targetLaneOffset = magneticTarget
                    rv.targetDepth = car.normalizedDepth
                    rv.isActive = true
                    rv.isBraking = car.isBraking
                    renderVehicles[car.id] = rv
                } else {
                    renderVehicles[car.id] = RenderVehicle(
                        id: car.id,
                        vehicleType: car.vehicleType,
                        discreteLane: car.laneOffset,
                        displayLaneOffset: magneticTarget,
                        targetLaneOffset: magneticTarget,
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

            // Sync fixed-pole 3D roadside Vietnamese traffic signs (fade-in/out only, stationary poles)
            let activeSignIds = Set(snap.detectedSigns.map { $0.id })
            for s in snap.detectedSigns {
                if var rs = renderSigns[s.id] {
                    rs.kind = s.kind
                    rs.label = s.label
                    rs.side = s.side
                    rs.isActive = true
                    renderSigns[s.id] = rs
                } else {
                    renderSigns[s.id] = RenderSign(
                        id: s.id,
                        kind: s.kind,
                        label: s.label,
                        side: s.side,
                        alpha: 0.0,
                        isActive: true
                    )
                }
            }
            for key in Array(renderSigns.keys) {
                if !activeSignIds.contains(key) {
                    renderSigns[key]?.isActive = false
                }
            }
        } else {
            for key in Array(renderVehicles.keys) {
                renderVehicles[key]?.isActive = false
            }
            for key in Array(renderSigns.keys) {
                renderSigns[key]?.isActive = false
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

        var signsToRemove: [String] = []
        for (id, var rs) in renderSigns {
            let prevAlpha = rs.alpha
            if rs.isActive {
                rs.alpha = min(1.0, rs.alpha + fadeInStep)
            } else {
                rs.alpha = max(0.0, rs.alpha - fadeOutStep)
                if rs.alpha <= 0.01 {
                    signsToRemove.append(id)
                }
            }
            if abs(rs.alpha - prevAlpha) > 0.002 {
                needsRedraw = true
            }
            renderSigns[id] = rs
        }
        for id in signsToRemove {
            renderSigns.removeValue(forKey: id)
            needsRedraw = true
        }

        // Smooth 60fps glide for the solid ego-lane lead-distance bar
        if snap.aiCameraActive, let lead = snap.detectedVehicles.filter({ $0.laneOffset == 0 }).min(by: { $0.estimatedMeters < $1.estimatedMeters }) {
            let norm = max(0.0, min(1.0, lead.normalizedDepth))
            if !hasLeadLineT {
                displayLeadLineT = norm
                hasLeadLineT = true
            } else if abs(norm - displayLeadLineT) > 0.0005 {
                displayLeadLineT += (norm - displayLeadLineT) * posLerp
                needsRedraw = true
            }
        } else {
            hasLeadLineT = false
        }

        if needsRedraw {
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 20, rect.height > 20 else { return }

        let isDark = isHudMirrorMode || (traitCollection.userInterfaceStyle == .dark)
        let snap = TelemetryStore.shared.snapshot
        let isNightGlow = isDark || snap.isNightVisionActive
        let rawLaneCount = max(2, min(4, snap.autoLaneCount))
        let hasLeftLaneVehicle = snap.aiCameraActive && renderVehicles.values.contains { $0.alpha > 0.05 && ($0.discreteLane < 0 || $0.displayLaneOffset < -0.42) }
        let laneCount = (rawLaneCount == 2 && hasLeftLaneVehicle) ? 3 : rawLaneCount
        let speedKmh = snap.speedKmh ?? 0
        let isOverspeed = speedKmh > snap.speedLimitKmh && speedKmh > 0
        let isDanger = isOverspeed || snap.fcwWarning

        let w = rect.width
        let h = rect.height
        let isLandscape = w > h
        let topInset = max(safeAreaInsets.top + 8, viewportInsets.top)
        let bottomInset = max(safeAreaInsets.bottom, viewportInsets.bottom)
        let visibleBottomY = max(topInset + 160, h - bottomInset)
        let visibleH = max(160, visibleBottomY - topInset)
        let horizonY = topInset + visibleH * (isLandscape ? 0.16 : 0.22)
        let roadSpanY = max(120, h - horizonY)

        // 1. Sky Backdrop (richer night horizon depth when dark or low-light vision active)
        ctx.saveGState()
        let skyColors: [CGColor] = isHudMirrorMode
            ? [UIColor.black.cgColor, UIColor(red: 4/255, green: 8/255, blue: 15/255, alpha: 1).cgColor]
            : (isNightGlow
                ? [
                    UIColor(red: 4/255, green: 7/255, blue: 16/255, alpha: 1).cgColor,
                    UIColor(red: 11/255, green: 21/255, blue: 40/255, alpha: 1).cgColor,
                    UIColor(red: 22/255, green: 38/255, blue: 64/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 214/255, green: 229/255, blue: 245/255, alpha: 1).cgColor,
                    UIColor(red: 238/255, green: 244/255, blue: 250/255, alpha: 1).cgColor
                  ])
        let skyLocs: [CGFloat] = (!isHudMirrorMode && isNightGlow) ? [0, 0.70, 1] : [0, 1]
        if let skyGrad = CGGradient(colorsSpace: rgbColorSpace, colors: skyColors as CFArray, locations: skyLocs) {
            ctx.drawLinearGradient(skyGrad, start: CGPoint(x: w * 0.5, y: 0), end: CGPoint(x: w * 0.5, y: horizonY), options: [])
        }
        ctx.restoreGState()

        // 2. Ground / Shoulder Backdrop
        ctx.saveGState()
        let groundColors: [CGColor] = isHudMirrorMode
            ? [UIColor.black.cgColor, UIColor.black.cgColor]
            : (isDark
                ? [
                    UIColor(red: 11/255, green: 16/255, blue: 26/255, alpha: 1).cgColor,
                    UIColor(red: 8/255, green: 11/255, blue: 18/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 212/255, green: 221/255, blue: 230/255, alpha: 1).cgColor,
                    UIColor(red: 194/255, green: 204/255, blue: 216/255, alpha: 1).cgColor
                  ])
        if let gGrad = CGGradient(colorsSpace: rgbColorSpace, colors: groundColors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gGrad, start: CGPoint(x: w * 0.5, y: horizonY), end: CGPoint(x: w * 0.5, y: h), options: [])
        }
        ctx.restoreGState()

        // 3. Ego-Centered Straight 3D Highway Geometry (ego lane ALWAYS centered & parallel in 2/3/4 lanes!)
        let centerX = w * 0.5
        let isMotorbike = (snap.navVehicleMode == .motorbike)
        let egoLaneIndex = isMotorbike ? (laneCount - 1) : (laneCount == 2 ? 0 : (laneCount / 2))
        let egoCenterSlot = CGFloat(egoLaneIndex) + 0.5
        let effectiveRoadW = isLandscape ? min(w * 0.72, h * 1.45) : w
        let topLaneW = (effectiveRoadW * 0.34) / 3.0
        let botLaneW = (effectiveRoadW * 1.56) / 3.0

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
        if let roadGrad = CGGradient(colorsSpace: rgbColorSpace, colors: asphaltColors as CFArray, locations: [0, 0.55, 1]) {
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
        if let rGrad = CGGradient(colorsSpace: rgbColorSpace, colors: ribbonColors as CFArray, locations: [0, 0.5, 1]) {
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

        // 6B. Scrolling 3D Perspective Roadside Reflective Guide Posts / Bollards (both outer shoulders)
        ctx.saveGState()
        let bollardCount = 8
        for sideSlot in [CGFloat(-0.14), CGFloat(laneCount) + 0.14] {
            for i in 0..<bollardCount {
                let raw = (CGFloat(i) + scrollPhase) / CGFloat(bollardCount)
                let t = raw * raw
                if t <= 0.04 || t >= 0.99 { continue }
                let bx = laneX(index: sideSlot, at: t)
                let by = horizonY + (h - horizonY) * t
                guard bx > -8 && bx < w + 8 else { continue }
                let postH = 4.0 + t * 20.0
                let postW = max(1.6, 1.4 + t * 3.6)
                let alpha = min(0.85, 0.18 + t * 0.68)
                ctx.setFillColor((isNightGlow ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: alpha) : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: alpha)).cgColor)
                ctx.fill(CGRect(x: bx - postW * 0.5, y: by - postH, width: postW, height: postH))
                let refColor = (sideSlot < 0)
                    ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: min(1.0, alpha + 0.12))
                    : UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: min(1.0, alpha + 0.12))
                ctx.setFillColor(refColor.cgColor)
                ctx.fill(CGRect(x: bx - postW * 0.5, y: by - postH + postH * 0.12, width: postW, height: max(1.5, postH * 0.24)))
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
        if let mGrad = CGGradient(colorsSpace: rgbColorSpace, colors: mistColors as CFArray, locations: [0, 1]) {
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
            let baseFont = roadNameBaseFont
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

        // Compute viewport-aware vertical bands so Ego Car & Lead Cars NEVER clip behind bottomSheet or HUD
        let visibleBottomT = max(0.45, min(0.96, (visibleBottomY - horizonY) / roadSpanY))
        let egoT: CGFloat = max(0.38, min(0.76, visibleBottomT * (isLandscape ? 0.72 : 0.76)))
        let maxLeadT: CGFloat = max(0.18, egoT - (isLandscape ? 0.19 : 0.16))
        let minLeadT: CGFloat = 0.08

        let safeDistM = SafeDistanceCalc.minSafeDistanceM(for: speedKmh > 0 ? speedKmh : snap.speedLimitKmh) ?? 35
        let centerLeadCar = snap.aiCameraActive ? snap.detectedVehicles.first(where: { $0.laneOffset == 0 }) : nil
        let isTooClose = (centerLeadCar != nil) && ((centerLeadCar?.estimatedMeters ?? 999) < safeDistM) && (speedKmh >= 15)

        // 8. True-Aspect-Ratio Compact Ego Car (always framed inside visible viewport!)
        let egoY = horizonY + roadSpanY * egoT
        let egoCenterX = laneCenterX(lane: egoLaneIndex, at: egoT)
        let egoLaneW = singleLaneWidth(at: egoT)
        let egoAspect: CGFloat = egoCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
        let egoW = min(egoLaneW * 0.48, isLandscape ? 68 : 84)
        let egoH = egoW * egoAspect

        if isNightGlow {
            ctx.saveGState()
            let coneReach = max(72, egoLaneW * 1.45)
            let coneTipX = egoCenterX + displayCurvature * 28.0
            for sign in [CGFloat(-1), CGFloat(1)] {
                let lx = egoCenterX + sign * egoW * 0.30
                let ly = egoY - egoH * 0.38
                let conePath = UIBezierPath()
                conePath.move(to: CGPoint(x: lx - 3, y: ly))
                conePath.addLine(to: CGPoint(x: lx + 3, y: ly))
                conePath.addLine(to: CGPoint(x: coneTipX + sign * egoW * 0.92, y: ly - coneReach))
                conePath.addLine(to: CGPoint(x: coneTipX + sign * egoW * 0.08, y: ly - coneReach))
                conePath.close()
                ctx.saveGState()
                ctx.addPath(conePath.cgPath)
                ctx.clip()
                let coneColors: [CGColor] = [
                    UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.26).cgColor,
                    UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.0).cgColor
                ]
                if let cGrad = CGGradient(colorsSpace: rgbColorSpace, colors: coneColors as CFArray, locations: [0, 1]) {
                    ctx.drawLinearGradient(cGrad, start: CGPoint(x: lx, y: ly), end: CGPoint(x: coneTipX + sign * egoW * 0.5, y: ly - coneReach), options: [])
                }
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // 9. Real AI-Detected Vehicles (Closest 1 per lane, silky 60fps fade/glide)
        var renderedLeadMarker: (t: CGFloat, y: CGFloat, meters: Int, alpha: CGFloat)? = nil
        if !renderVehicles.isEmpty {
            let leadAspect: CGFloat = leadCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
            let sortedCars = renderVehicles.values.sorted { $0.displayDepth > $1.displayDepth }
            for car in sortedCars {
                let rawContinuousLane = CGFloat(egoLaneIndex) + car.displayLaneOffset
                guard rawContinuousLane >= -1.25 && rawContinuousLane <= CGFloat(laneCount) + 0.25 else { continue }
                guard car.alpha > 0.02 else { continue }
                let clampedLane = max(0.0, min(CGFloat(laneCount - 1), rawContinuousLane))
                let laneSlot = clampedLane + 0.5

                let rawT = maxLeadT - car.displayDepth * (maxLeadT - minLeadT)
                let isSideLane = car.discreteLane != 0 || abs(car.displayLaneOffset) >= 0.45
                let upperT = isSideLane ? min(egoT + 0.04, 0.82) : maxLeadT
                let t = max(minLeadT, min(upperT, rawT))
                let carY = horizonY + roadSpanY * t
                let carX = laneX(index: laneSlot, at: t)
                let laneW = singleLaneWidth(at: t)

                // Align vehicle heading straight down its converging 3D lane ray toward the vanishing point
                let tNear = min(1.0, t + 0.08)
                let tFar = max(0.0, t - 0.08)
                let dxRay = laneX(index: laneSlot, at: tFar) - laneX(index: laneSlot, at: tNear)
                let dyRay = (horizonY + roadSpanY * tFar) - (horizonY + roadSpanY * tNear)
                let laneHeadingAngle = max(-0.22, min(0.22, atan2(dxRay, -dyRay) * 0.65))

                let baseCarW = min(laneW * 0.44, isLandscape ? 52 : 64)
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
                    localW = min(laneW * 0.52, isLandscape ? 62 : 74)
                    localH = localW * 1.32
                case .bus:
                    localW = min(laneW * 0.54, isLandscape ? 64 : 76)
                    localH = localW * 1.38
                }
                let localRect = CGRect(x: -localW * 0.5, y: -localH * 0.5, width: localW, height: localH)

                if car.discreteLane == 0, let liveMatch = snap.detectedVehicles.first(where: { $0.id == car.id }) {
                    if renderedLeadMarker == nil || liveMatch.estimatedMeters < renderedLeadMarker!.meters {
                        let smoothT = hasLeadLineT
                            ? max(minLeadT, min(egoT - 0.03, maxLeadT - displayLeadLineT * (maxLeadT - minLeadT) + (localH * 0.5 + 4) / max(1, roadSpanY)))
                            : max(minLeadT, min(egoT - 0.03, (carY + localH * 0.5 + 4 - horizonY) / max(1, roadSpanY)))
                        renderedLeadMarker = (smoothT, horizonY + roadSpanY * smoothT, liveMatch.estimatedMeters, car.alpha)
                    }
                }

                ctx.saveGState()
                ctx.setAlpha(car.alpha)
                ctx.translateBy(x: carX, y: carY)
                ctx.rotate(by: laneHeadingAngle)
                switch car.vehicleType {
                case .car:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.32)
                    if let img = leadCarImage {
                        img.draw(in: localRect)
                    }
                case .motorbike, .bicycle:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.30)
                    draw3DMotorbike(ctx: ctx, rect: localRect, isBicycle: car.vehicleType == .bicycle)
                case .truck:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.38)
                    draw3DTruck(ctx: ctx, rect: localRect)
                case .bus:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.38)
                    draw3DBus(ctx: ctx, rect: localRect)
                }
                if car.isBraking {
                    drawBrakeLightGlow(ctx: ctx, rect: localRect, kind: car.vehicleType)
                }
                ctx.restoreGState()
            }
        }

        // 9B. Solid Glowing Color Bar ONLY for the Closest Vehicle Ahead (no dashed line!)
        var leadSkyInfo: (meters: Int, color: UIColor, ttc: Double?, alpha: CGFloat)? = nil
        if let marker = renderedLeadMarker, marker.alpha > 0.12 {
            let pulse = 0.72 + 0.28 * sin(pulsePhase)
            let lineColor: UIColor
            if snap.fcwWarning || (isTooClose && marker.meters <= max(10, safeDistM / 2)) {
                lineColor = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: pulse)
            } else if isTooClose || snap.leadVehicleBraking {
                lineColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.94)
            } else {
                lineColor = UIColor(red: 16/255, green: 214/255, blue: 185/255, alpha: 0.94)
            }
            let barLeftX = laneX(index: CGFloat(egoLaneIndex) + 0.06, at: marker.t)
            let barRightX = laneX(index: CGFloat(egoLaneIndex + 1) - 0.06, at: marker.t)

            ctx.saveGState()
            ctx.setAlpha(marker.alpha)
            // Soft outer glow across ego lane width
            ctx.setStrokeColor(lineColor.withAlphaComponent(0.32).cgColor)
            ctx.setLineWidth(8.0)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: barLeftX, y: marker.y))
            ctx.addLine(to: CGPoint(x: barRightX, y: marker.y))
            ctx.strokePath()
            // Crisp solid lane-width color line
            ctx.setStrokeColor(lineColor.cgColor)
            ctx.setLineWidth(3.0)
            ctx.move(to: CGPoint(x: barLeftX, y: marker.y))
            ctx.addLine(to: CGPoint(x: barRightX, y: marker.y))
            ctx.strokePath()
            ctx.restoreGState()

            leadSkyInfo = (marker.meters, lineColor, snap.leadTtcSeconds, marker.alpha)
        }

        // 10. Studio 3D Ego Sedan Sprite (True aspect ratio, compact inside lane)
        let egoRect = CGRect(x: egoCenterX - egoW * 0.5, y: egoY - egoH * 0.5, width: egoW, height: egoH)
        ctx.saveGState()
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.42).cgColor)
        ctx.fillEllipse(in: CGRect(x: egoRect.minX + egoW * 0.12, y: egoRect.maxY - egoH * 0.14, width: egoW * 0.76, height: egoH * 0.16))
        ctx.restoreGState()

        if let egoImg = egoCarImage {
            ctx.saveGState()
            ctx.translateBy(x: egoRect.midX, y: egoRect.midY)
            ctx.rotate(by: displayCurvature * 0.04)
            egoImg.draw(in: CGRect(x: -egoW * 0.5, y: -egoH * 0.5, width: egoW, height: egoH))
            ctx.restoreGState()
        }

        // 10B. 3D Overhead Traffic Light Gantry (appears above horizon when Red/Yellow/Green detected)
        let hasGantry = snap.aiCameraActive && snap.aiTrafficLightState != nil
        if snap.aiCameraActive, let tlState = snap.aiTrafficLightState {
            let gantryX = laneX(index: CGFloat(laneCount) * 0.5, at: 0.04)
            let gantryY = max(topInset + 56, horizonY - 12)
            draw3DTrafficLightGantry(ctx: ctx, center: CGPoint(x: gantryX, y: gantryY), state: tlState, isLandscape: isLandscape)
        }

        // 10C. FIXED Non-Moving 3D Roadside Vietnamese QCVN 41:2019 Signposts (left & right shoulders)
        if !renderSigns.isEmpty {
            let fixedSignT: CGFloat = 0.27
            let fixedSize: CGFloat = isLandscape ? 32 : 38
            let leftSigns = renderSigns.values.filter { $0.side < 0 && $0.alpha > 0.02 }.sorted { $0.id < $1.id }
            let rightSigns = renderSigns.values.filter { $0.side >= 0 && $0.alpha > 0.02 }.sorted { $0.id < $1.id }

            for (sideIdx, group) in [leftSigns, rightSigns].enumerated() where !group.isEmpty {
                let shoulderSlot: CGFloat = sideIdx == 0 ? -0.24 : (CGFloat(laneCount) + 0.24)
                let baseX = max(28, min(w - 28, laneX(index: shoulderSlot, at: fixedSignT)))
                let groundY = horizonY + roadSpanY * fixedSignT
                var stackIdx = 0
                for s in group.prefix(2) {
                    let verticalOffset = CGFloat(stackIdx) * (fixedSize * 1.12)
                    ctx.saveGState()
                    ctx.setAlpha(s.alpha)
                    draw3DRoadsideSign(ctx: ctx, basePoint: CGPoint(x: baseX, y: groundY), signSize: fixedSize, verticalStackOffset: verticalOffset, kind: s.kind)
                    ctx.restoreGState()
                    stackIdx += 1
                }
            }
        }

        // 10D. Clean Closest-Vehicle Distance Readout in Open Sky Space Above Horizon
        if let info = leadSkyInfo {
            let distText: String
            if let ttc = info.ttc, ttc <= 4.5 {
                distText = String(format: "%d m • TTC %.1fs", info.meters, ttc)
            } else {
                distText = "\(info.meters) m"
            }
            let bigFont = UIFont.monospacedDigitSystemFont(ofSize: isLandscape ? 16 : 20, weight: .heavy)
            let sh = NSShadow()
            sh.shadowColor = UIColor.black.withAlphaComponent(0.50)
            sh.shadowBlurRadius = 4
            sh.shadowOffset = CGSize(width: 0, height: 1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: bigFont,
                .foregroundColor: isDark ? UIColor.white : UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1),
                .shadow: sh
            ]
            let sz = (distText as NSString).size(withAttributes: attrs)
            let skyTop = topInset + (isLandscape ? 8 : 16)
            let skyBottom = hasGantry ? (horizonY - 38) : (horizonY - 14)
            let distY = max(skyTop, min(skyBottom - sz.height, skyTop + (skyBottom - skyTop) * 0.35))
            let distRect = CGRect(x: centerX - sz.width * 0.5, y: distY, width: sz.width, height: sz.height)

            ctx.saveGState()
            ctx.setAlpha(info.alpha)
            let pillPadX: CGFloat = 14
            let pillRect = distRect.insetBy(dx: -pillPadX, dy: -4)
            ctx.setFillColor(info.color.withAlphaComponent(0.24).cgColor)
            ctx.setStrokeColor(info.color.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.5)
            let path = UIBezierPath(roundedRect: pillRect, cornerRadius: pillRect.height * 0.5)
            ctx.addPath(path.cgPath)
            ctx.drawPath(using: .fillStroke)
            (distText as NSString).draw(in: distRect, withAttributes: attrs)
            ctx.restoreGState()
        }

        // 11. Compact AI Traffic Light / Vietnam Sign Alert Pill (bounded cleanly between top controls & horizon)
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
                let attrs: [NSAttributedString.Key: Any] = [.font: alertPillFont, .foregroundColor: UIColor.white]
                let sz = (text as NSString).size(withAttributes: attrs)
                let maxPillW = max(120, w - 132)
                let pillW = min(maxPillW, sz.width + 26)
                let pillH: CGFloat = 28
                let pillY = max(topInset + 8, min(horizonY - pillH - 6, topInset + 56))
                let pillRect = CGRect(x: centerX - pillW * 0.5, y: pillY, width: pillW, height: pillH)
                ctx.saveGState()
                ctx.setFillColor(alertTint.withAlphaComponent(0.94).cgColor)
                ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5).cgPath)
                ctx.fillPath()
                let drawW = min(sz.width, pillW - 18)
                (text as NSString).draw(
                    with: CGRect(x: pillRect.midX - drawW * 0.5, y: pillRect.midY - sz.height * 0.5, width: drawW, height: sz.height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: attrs,
                    context: nil
                )
                ctx.restoreGState()
            }
        }

        // 12. Subtle Peripheral Danger Edge Vignette (FCW / Pedestrian / LDW)
        if snap.aiCameraActive && (snap.fcwWarning || snap.pedestrianWarning || snap.ldwDirection != 0) {
            let pulseAlpha: CGFloat = 0.20 + 0.24 * (0.5 + 0.5 * sin(pulsePhase))
            let edgeTint = snap.pedestrianWarning && !snap.fcwWarning
                ? UIColor(red: 234/255, green: 88/255, blue: 12/255, alpha: pulseAlpha)
                : UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: pulseAlpha)
            ctx.saveGState()
            ctx.setStrokeColor(edgeTint.cgColor)
            ctx.setLineWidth(10)
            ctx.stroke(rect.insetBy(dx: 5, dy: 5))
            ctx.restoreGState()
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
        guard let grad = CGGradient(colorsSpace: rgbColorSpace, colors: glowColors as CFArray, locations: [0.0, 0.45, 1.0]) else {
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

    /// 3D Overhead Traffic Light Housing + Glowing Active Signal Bloom
    private func draw3DTrafficLightGantry(ctx: CGContext, center: CGPoint, state: String, isLandscape: Bool) {
        ctx.saveGState()
        let boxW: CGFloat = isLandscape ? 60 : 68
        let boxH: CGFloat = isLandscape ? 22 : 26
        let housingRect = CGRect(x: center.x - boxW * 0.5, y: center.y - boxH * 0.5, width: boxW, height: boxH)

        // Subtle overhead pole arms
        ctx.setStrokeColor(UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 0.72).cgColor)
        ctx.setLineWidth(2.4)
        ctx.move(to: CGPoint(x: housingRect.minX - 24, y: center.y))
        ctx.addLine(to: CGPoint(x: housingRect.maxX + 24, y: center.y))
        ctx.strokePath()

        // Dark housing body
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.96).cgColor)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1.2)
        let housingPath = UIBezierPath(roundedRect: housingRect, cornerRadius: 6)
        ctx.addPath(housingPath.cgPath)
        ctx.drawPath(using: .fillStroke)

        let lensR: CGFloat = (boxH - 8) * 0.5
        let xs: [CGFloat] = [housingRect.minX + boxW * 0.22, housingRect.midX, housingRect.maxX - boxW * 0.22]
        let defs: [(match: String, on: UIColor, off: UIColor)] = [
            ("Đỏ", UIColor(red: 255/255, green: 45/255, blue: 45/255, alpha: 1), UIColor(red: 70/255, green: 24/255, blue: 24/255, alpha: 1)),
            ("Vàng", UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1), UIColor(red: 74/255, green: 58/255, blue: 16/255, alpha: 1)),
            ("Xanh", UIColor(red: 34/255, green: 197/255, blue: 94/255, alpha: 1), UIColor(red: 20/255, green: 60/255, blue: 34/255, alpha: 1))
        ]

        for i in 0..<3 {
            let pt = CGPoint(x: xs[i], y: center.y)
            let isLit = (state == defs[i].match)
            if isLit {
                let glowCols: [CGColor] = [defs[i].on.withAlphaComponent(0.85).cgColor, defs[i].on.withAlphaComponent(0.0).cgColor]
                if let g = CGGradient(colorsSpace: rgbColorSpace, colors: glowCols as CFArray, locations: [0, 1]) {
                    ctx.drawRadialGradient(g, startCenter: pt, startRadius: 1, endCenter: pt, endRadius: lensR * 2.5, options: [])
                }
            }
            ctx.setFillColor((isLit ? defs[i].on : defs[i].off).cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - lensR, y: pt.y - lensR, width: lensR * 2, height: lensR * 2))
        }
        ctx.restoreGState()
    }

    /// 3D Roadside Vietnamese QCVN 41:2019 Sign Artwork mounted on a metallic pole
    private func draw3DRoadsideSign(ctx: CGContext, basePoint: CGPoint, signSize: CGFloat, verticalStackOffset: CGFloat, kind: VnSignVisualKind) {
        ctx.saveGState()
        let poleH = signSize * 1.45 + verticalStackOffset
        let signCenter = CGPoint(x: basePoint.x, y: basePoint.y - poleH)

        // Metallic pole + ground shadow
        if verticalStackOffset < 1 {
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.28).cgColor)
            ctx.fillEllipse(in: CGRect(x: basePoint.x - 8, y: basePoint.y - 3, width: 16, height: 6))
            ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.90).cgColor)
            ctx.setLineWidth(3.0)
            ctx.move(to: basePoint)
            ctx.addLine(to: CGPoint(x: signCenter.x, y: signCenter.y))
            ctx.strokePath()
        }

        let r = signSize * 0.5
        let rect = CGRect(x: signCenter.x - r, y: signCenter.y - r, width: signSize, height: signSize)
        let redColor = UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1)
        let blueColor = UIColor(red: 29/255, green: 78/255, blue: 216/255, alpha: 1)
        let yellowColor = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1)

        func drawRedCircleSign(symbol: (() -> Void)? = nil) {
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(redColor.cgColor)
            ctx.setLineWidth(max(3.0, signSize * 0.13))
            ctx.strokeEllipse(in: rect.insetBy(dx: signSize * 0.065, dy: signSize * 0.065))
            symbol?()
        }

        func drawSlash() {
            ctx.setStrokeColor(redColor.cgColor)
            ctx.setLineWidth(max(2.6, signSize * 0.11))
            ctx.move(to: CGPoint(x: rect.minX + signSize * 0.24, y: rect.minY + signSize * 0.24))
            ctx.addLine(to: CGPoint(x: rect.maxX - signSize * 0.24, y: rect.maxY - signSize * 0.24))
            ctx.strokePath()
        }

        func drawWarningTriangle(glyph: String) {
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: signCenter.x, y: rect.minY + 1))
            tri.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 2))
            tri.addLine(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 2))
            tri.close()
            ctx.setFillColor(yellowColor.cgColor)
            ctx.setStrokeColor(redColor.cgColor)
            ctx.setLineWidth(max(2.6, signSize * 0.11))
            ctx.setLineJoin(.round)
            ctx.addPath(tri.cgPath)
            ctx.drawPath(using: .fillStroke)
            let f = UIFont.systemFont(ofSize: max(10, signSize * 0.42), weight: .heavy)
            let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
            let s = (glyph as NSString).size(withAttributes: a)
            (glyph as NSString).draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: rect.maxY - s.height - signSize * 0.12), withAttributes: a)
        }

        func drawUrbanRect(isEnd: Bool) {
            let box = CGRect(x: signCenter.x - r * 1.15, y: signCenter.y - r * 0.72, width: signSize * 1.15, height: signSize * 0.72)
            ctx.setFillColor(blueColor.cgColor)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 3).cgPath)
            ctx.drawPath(using: .fillStroke)
            // White city skyline silhouette
            ctx.setFillColor(UIColor.white.cgColor)
            let baseY = box.maxY - 3
            ctx.fill(CGRect(x: box.minX + 4, y: baseY - 6, width: 6, height: 6))
            ctx.fill(CGRect(x: box.minX + 11, y: baseY - 12, width: 7, height: 12))
            ctx.fill(CGRect(x: box.minX + 19, y: baseY - 8, width: 6, height: 8))
            ctx.fill(CGRect(x: box.minX + 26, y: baseY - 10, width: 8, height: 10))
            if isEnd {
                ctx.setStrokeColor(redColor.cgColor)
                ctx.setLineWidth(3.0)
                ctx.move(to: CGPoint(x: box.minX + 3, y: box.maxY - 3))
                ctx.addLine(to: CGPoint(x: box.maxX - 3, y: box.minY + 3))
                ctx.strokePath()
            }
        }

        switch kind {
        case .speedLimit(let v):
            drawRedCircleSign {
                let txt = "\(v)" as NSString
                let font = UIFont.monospacedDigitSystemFont(ofSize: max(10, signSize * (v >= 100 ? 0.34 : 0.41)), weight: .heavy)
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
                let sz = txt.size(withAttributes: attrs)
                txt.draw(at: CGPoint(x: signCenter.x - sz.width * 0.5, y: signCenter.y - sz.height * 0.5), withAttributes: attrs)
            }
        case .minSpeedLimit(let v):
            // Vietnam QCVN 41:2019 R.306: solid blue circle, crisp white outer rim, bold white digits
            ctx.setFillColor(blueColor.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(max(2.0, signSize * 0.08))
            ctx.strokeEllipse(in: rect.insetBy(dx: signSize * 0.04, dy: signSize * 0.04))
            let txt = "\(v)" as NSString
            let font = UIFont.monospacedDigitSystemFont(ofSize: max(10, signSize * (v >= 100 ? 0.34 : 0.42)), weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
            let sz = txt.size(withAttributes: attrs)
            txt.draw(at: CGPoint(x: signCenter.x - sz.width * 0.5, y: signCenter.y - sz.height * 0.5), withAttributes: attrs)
        case .stop:
            let oct = UIBezierPath()
            for i in 0..<8 {
                let ang = CGFloat(i) * (.pi / 4.0) + (.pi / 8.0)
                let p = CGPoint(x: signCenter.x + cos(ang) * r, y: signCenter.y + sin(ang) * r)
                if i == 0 { oct.move(to: p) } else { oct.addLine(to: p) }
            }
            oct.close()
            ctx.setFillColor(redColor.cgColor)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(2.0)
            ctx.addPath(oct.cgPath)
            ctx.drawPath(using: .fillStroke)
            let txt = "STOP" as NSString
            let f = UIFont.systemFont(ofSize: max(7.5, signSize * 0.25), weight: .black)
            let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white]
            let s = txt.size(withAttributes: a)
            txt.draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: signCenter.y - s.height * 0.5), withAttributes: a)
        case .noEntry:
            ctx.setFillColor(redColor.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: rect.minX + signSize * 0.16, y: signCenter.y - signSize * 0.11, width: signSize * 0.68, height: signSize * 0.22))
        case .noOvertaking:
            drawRedCircleSign {
                ctx.setFillColor(redColor.cgColor)
                ctx.fill(CGRect(x: rect.minX + signSize * 0.22, y: signCenter.y - signSize * 0.12, width: signSize * 0.22, height: signSize * 0.24))
                ctx.setFillColor(UIColor.black.cgColor)
                ctx.fill(CGRect(x: signCenter.x + signSize * 0.06, y: signCenter.y - signSize * 0.12, width: signSize * 0.22, height: signSize * 0.24))
            }
        case .noLeftTurn:
            drawRedCircleSign {
                let txt = "↰" as NSString
                let f = UIFont.systemFont(ofSize: max(12, signSize * 0.52), weight: .bold)
                let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
                let s = txt.size(withAttributes: a)
                txt.draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: signCenter.y - s.height * 0.5), withAttributes: a)
                drawSlash()
            }
        case .noRightTurn:
            drawRedCircleSign {
                let txt = "↱" as NSString
                let f = UIFont.systemFont(ofSize: max(12, signSize * 0.52), weight: .bold)
                let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
                let s = txt.size(withAttributes: a)
                txt.draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: signCenter.y - s.height * 0.5), withAttributes: a)
                drawSlash()
            }
        case .noUTurn:
            drawRedCircleSign {
                let txt = "↶" as NSString
                let f = UIFont.systemFont(ofSize: max(12, signSize * 0.52), weight: .bold)
                let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black]
                let s = txt.size(withAttributes: a)
                txt.draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: signCenter.y - s.height * 0.5), withAttributes: a)
                drawSlash()
            }
        case .noCars, .noMoto, .noTruck, .noHorn, .genericProhibition:
            drawRedCircleSign { drawSlash() }
        case .noStopping:
            ctx.setFillColor(blueColor.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(redColor.cgColor)
            ctx.setLineWidth(max(3.0, signSize * 0.13))
            ctx.strokeEllipse(in: rect.insetBy(dx: signSize * 0.065, dy: signSize * 0.065))
            drawSlash()
            ctx.move(to: CGPoint(x: rect.maxX - signSize * 0.24, y: rect.minY + signSize * 0.24))
            ctx.addLine(to: CGPoint(x: rect.minX + signSize * 0.24, y: rect.maxY - signSize * 0.24))
            ctx.strokePath()
        case .noParking:
            ctx.setFillColor(blueColor.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(redColor.cgColor)
            ctx.setLineWidth(max(3.0, signSize * 0.13))
            ctx.strokeEllipse(in: rect.insetBy(dx: signSize * 0.065, dy: signSize * 0.065))
            drawSlash()
        case .pedestrianWarning:
            drawWarningTriangle(glyph: "!" )
        case .childrenWarning:
            drawWarningTriangle(glyph: "!" )
        case .curveWarning:
            drawWarningTriangle(glyph: "↱")
        case .trafficLightAhead:
            drawWarningTriangle(glyph: "!")
        case .roadWork:
            drawWarningTriangle(glyph: "!")
        case .speedBump:
            drawWarningTriangle(glyph: "!")
        case .genericWarning:
            drawWarningTriangle(glyph: "!")
        case .urbanStart:
            drawUrbanRect(isEnd: false)
        case .urbanEnd:
            drawUrbanRect(isEnd: true)
        case .endSpeedLimit, .endAllProhibition:
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(UIColor.darkGray.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setLineWidth(3.0)
            ctx.move(to: CGPoint(x: rect.minX + signSize * 0.22, y: rect.maxY - signSize * 0.22))
            ctx.addLine(to: CGPoint(x: rect.maxX - signSize * 0.22, y: rect.minY + signSize * 0.22))
            ctx.strokePath()
        case .roundabout, .cameraZone, .genericInfo:
            ctx.setFillColor(blueColor.cgColor)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.fillEllipse(in: rect)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
            let glyph = (kind == .cameraZone) ? "C" : ((kind == .roundabout) ? "⟳" : "i")
            let f = UIFont.systemFont(ofSize: max(11, signSize * 0.44), weight: .heavy)
            let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white]
            let s = (glyph as NSString).size(withAttributes: a)
            (glyph as NSString).draw(at: CGPoint(x: signCenter.x - s.width * 0.5, y: signCenter.y - s.height * 0.5), withAttributes: a)
        }

        ctx.restoreGState()
    }
}
