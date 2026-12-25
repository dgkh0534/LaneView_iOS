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
    private var displayLowBeamAlpha: CGFloat = 0.0
    private var displayHighBeamAlpha: CGFloat = 0.0
    private var displayEgoBrakeGlow: CGFloat = 0.0
    private var displayPitchOffset: CGFloat = 0.0
    private var essFlashPhase: CGFloat = 0.0
    private var ambientPhase: CGFloat = 0.0
    private var cruiseWavePhase: CGFloat = 0.0
    private var ambientTickAccum: CFTimeInterval = 0.0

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

        ambientPhase = (ambientPhase + CGFloat(dt) * 1.05).truncatingRemainder(dividingBy: .pi * 200.0)
        cruiseWavePhase = (cruiseWavePhase + CGFloat(dt) * (speedKmh > 0.5 ? max(0.45, speedKmh / 42.0) : 0.28)).truncatingRemainder(dividingBy: 1.0)
        if speedKmh <= 0.5 && !isHudMirrorMode {
            ambientTickAccum += dt
            let interval: CFTimeInterval = AppTheme.coolThermalMode ? 0.10 : 0.065
            if ambientTickAccum >= interval {
                ambientTickAccum = 0
                needsRedraw = true
            }
        } else {
            ambientTickAccum = 0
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
        let lightLerp = CGFloat(1.0 - exp(-dt * 8.0))

        // Smooth 60fps Automatic Matrix LED Headlights driven by real clock time + low-light AI + speed
        let comps = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let minutesNow = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)
        let isNightClock = (minutesNow >= 17 * 60 + 45) || (minutesNow < 6 * 60)
        let isLowLightScene = isNightClock || (snap.aiCameraActive && snap.isNightVisionActive) || isHudMirrorMode
        let hasCloseLeadCar = snap.aiCameraActive && snap.detectedVehicles.contains { $0.estimatedMeters <= 38 }
        let targetLowBeam: CGFloat = isLowLightScene ? 1.0 : 0.0
        let targetHighBeam: CGFloat = (isLowLightScene && (snap.speedKmh ?? 0) >= 75 && !hasCloseLeadCar) ? 1.0 : 0.0
        if abs(targetLowBeam - displayLowBeamAlpha) > 0.004 {
            displayLowBeamAlpha += (targetLowBeam - displayLowBeamAlpha) * lightLerp
            needsRedraw = true
        }
        if abs(targetHighBeam - displayHighBeamAlpha) > 0.004 {
            displayHighBeamAlpha += (targetHighBeam - displayHighBeamAlpha) * lightLerp
            needsRedraw = true
        }

        // Smooth 60fps GPS Deceleration Brake Lights + Longitudinal Pitch Squat/Dive
        let targetBrake: CGFloat = (snap.egoBrakingActive || snap.fcwWarning) ? 1.0 : 0.0
        if abs(targetBrake - displayEgoBrakeGlow) > 0.004 {
            displayEgoBrakeGlow += (targetBrake - displayEgoBrakeGlow) * lightLerp
            needsRedraw = true
        }
        let targetPitch: CGFloat = CGFloat(max(-1.0, min(1.0, snap.egoAccelerationMps2 / 3.5))) * 3.5
        if abs(targetPitch - displayPitchOffset) > 0.02 {
            displayPitchOffset += (targetPitch - displayPitchOffset) * lightLerp
            needsRedraw = true
        }
        if snap.egoHardBraking {
            essFlashPhase = (essFlashPhase + CGFloat(dt) * 18.0).truncatingRemainder(dividingBy: .pi * 2.0)
            needsRedraw = true
        } else if essFlashPhase != 0 {
            essFlashPhase = 0
            needsRedraw = true
        }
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
        let mapLaneCount = max(2, min(4, snap.autoLaneCount))
        let visualCount = snap.aiCameraActive ? (snap.visualLaneCount ?? 0) : 0
        let hasLeftLaneVehicle = snap.aiCameraActive && renderVehicles.values.contains { $0.alpha > 0.05 && ($0.discreteLane < 0 || $0.displayLaneOffset < -0.42) }
        let hasRightLaneVehicle = snap.aiCameraActive && renderVehicles.values.contains { $0.alpha > 0.05 && ($0.discreteLane > 0 || $0.displayLaneOffset > 0.42) }
        let minNeededLanes = (hasLeftLaneVehicle && hasRightLaneVehicle) ? 3 : (hasLeftLaneVehicle ? 3 : 2)
        let laneCount = max(2, min(4, max(mapLaneCount, max(visualCount, minNeededLanes))))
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

        if !isHudMirrorMode {
            drawSkyAtmosphere(
                ctx: ctx,
                width: w,
                horizonY: horizonY,
                centerX: w * 0.5,
                isNightGlow: isNightGlow,
                highBeamAlpha: displayHighBeamAlpha
            )
        }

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

        // 4B. Animated Forward Cruise / Radar Energy Chevrons along Ego Lane
        let visibleBottomTPreview = max(0.45, min(0.96, (visibleBottomY - horizonY) / roadSpanY))
        let egoTPreview: CGFloat = max(0.38, min(0.76, visibleBottomTPreview * (isLandscape ? 0.72 : 0.76)))
        let maxLeadTPreview: CGFloat = max(0.18, egoTPreview - (isLandscape ? 0.19 : 0.16))
        let minLeadTPreview: CGFloat = 0.08
        let leadCheck = snap.aiCameraActive ? snap.detectedVehicles.first(where: { $0.laneOffset == 0 }) : nil
        let safeCheckM = SafeDistanceCalc.minSafeDistanceM(for: speedKmh > 0 ? speedKmh : snap.speedLimitKmh) ?? 35
        let previewTooClose = (leadCheck != nil) && ((leadCheck?.estimatedMeters ?? 999) < safeCheckM) && (speedKmh >= 15)
        let chevronMaxT = hasLeadLineT ? max(minLeadTPreview + 0.04, maxLeadTPreview - displayLeadLineT * (maxLeadTPreview - minLeadTPreview) + 0.04) : egoTPreview - 0.05
        let chevronColor: UIColor = (snap.fcwWarning || snap.egoBrakingActive)
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : (previewTooClose
                ? UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
                : (isMotorbike
                    ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                    : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 1)))
        let chevronStartT = max(0.16, egoTPreview - 0.07)
        let chevronEndT = max(0.06, min(chevronStartT - 0.08, hasLeadLineT ? (maxLeadTPreview - displayLeadLineT * (maxLeadTPreview - minLeadTPreview) + 0.03) : 0.12))
        if chevronStartT > chevronEndT + 0.05 && chevronMaxT > 0.08 {
            drawCruiseRadarChevrons(
                ctx: ctx,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                egoLaneIndex: egoLaneIndex,
                startT: chevronStartT,
                endT: chevronEndT,
                tint: chevronColor,
                laneX: laneX
            )
        }

        // 5. 3D Navigation Target Lane Highlight + Curved 3D Turn Arrow (when approaching turn <= 250m)
        if snap.navTurnDirection != 0, let turnDist = snap.navTurnDistanceMeters, turnDist <= 250 {
            draw3DNavigationGuidance(
                ctx: ctx,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                laneCount: laneCount,
                egoLaneIndex: egoLaneIndex,
                direction: snap.navTurnDirection,
                laneX: laneX
            )
        }

        // 5B. 3D Outer Road Shoulder Curbs + Solid Edge Lines (curved) + LDW Departure Glow
        ctx.saveGState()
        let curbColor = isDark
            ? UIColor(red: 36/255, green: 47/255, blue: 66/255, alpha: 0.85)
            : UIColor(red: 168/255, green: 179/255, blue: 193/255, alpha: 0.90)
        for (c0, c1) in [(CGFloat(-0.055), CGFloat(0.0)), (CGFloat(laneCount), CGFloat(laneCount) + 0.055)] {
            let curbPath = UIBezierPath()
            curbPath.move(to: CGPoint(x: laneX(index: c0, at: 0), y: horizonY))
            for s in 0...curveSteps {
                let t = CGFloat(s) / CGFloat(curveSteps)
                curbPath.addLine(to: CGPoint(x: laneX(index: c1, at: t), y: horizonY + (h - horizonY) * t))
            }
            for s in stride(from: curveSteps, through: 0, by: -1) {
                let t = CGFloat(s) / CGFloat(curveSteps)
                curbPath.addLine(to: CGPoint(x: laneX(index: c0, at: t), y: horizonY + (h - horizonY) * t))
            }
            curbPath.close()
            ctx.setFillColor(curbColor.cgColor)
            ctx.addPath(curbPath.cgPath)
            ctx.fillPath()
        }
        ctx.restoreGState()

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

        // 6. Animated Perspective Dashed Lane Dividers (dynamically brightened inside active headlight zone)
        ctx.saveGState()
        let beamMinT: CGFloat = displayHighBeamAlpha > 0.15 ? 0.08 : (displayLowBeamAlpha > 0.15 ? 0.40 : 1.1)
        let beamBoost: CGFloat = displayHighBeamAlpha > 0.15 ? (0.20 * displayHighBeamAlpha) : (0.14 * displayLowBeamAlpha)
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
                let litBonus: CGFloat = (t1 >= beamMinT && t1 <= 0.80) ? beamBoost : 0.0
                let alpha = min(0.98, 0.22 + t1 * 0.74 + litBonus)
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(lineW)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: x0, y: y0))
                ctx.addLine(to: CGPoint(x: x1, y: y1))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        // 6B. Subtle Perspective Speed Streaks on Outer Asphalt Shoulders (when moving >= 20 km/h)
        if speedKmh >= 20 {
            ctx.saveGState()
            let streakAlphaScale = min(1.0, CGFloat(speedKmh - 18) / 70.0)
            for edgeSlot in [CGFloat(0.06), CGFloat(laneCount) - 0.06] {
                for i in 0..<5 {
                    let raw0 = (CGFloat(i) + scrollPhase * 1.4).truncatingRemainder(dividingBy: 5.0) / 5.0
                    let t0 = raw0 * raw0
                    let t1 = min(1.0, t0 + 0.08 * (0.4 + t0))
                    guard t0 > 0.08 && t1 <= 0.99 else { continue }
                    ctx.setStrokeColor(UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.10 + 0.22 * t0 * streakAlphaScale).cgColor)
                    ctx.setLineWidth(1.2 + t0 * 1.8)
                    ctx.setLineCap(.round)
                    ctx.move(to: CGPoint(x: laneX(index: edgeSlot, at: t0), y: horizonY + (h - horizonY) * t0))
                    ctx.addLine(to: CGPoint(x: laneX(index: edgeSlot, at: t1), y: horizonY + (h - horizonY) * t1))
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }

        // 6C. Scrolling 3D Perspective Roadside Reflective Guide Posts / Bollards (both outer shoulders)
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
                let isLitByBeams = (t >= beamMinT && t <= 0.78)
                ctx.setFillColor((isNightGlow ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: alpha) : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: alpha)).cgColor)
                ctx.fill(CGRect(x: bx - postW * 0.5, y: by - postH, width: postW, height: postH))
                let refAlpha = min(1.0, alpha + 0.12 + (isLitByBeams ? 0.24 : 0.0))
                let refColor = (sideSlot < 0)
                    ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: refAlpha)
                    : UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: refAlpha)
                ctx.setFillColor(refColor.cgColor)
                let refY = by - postH + postH * 0.12
                let refH = max(1.5, postH * 0.24)
                ctx.fill(CGRect(x: bx - postW * 0.5, y: refY, width: postW, height: refH))
                if isLitByBeams && isNightGlow {
                    let glintCols: [CGColor] = [refColor.withAlphaComponent(0.55).cgColor, refColor.withAlphaComponent(0.0).cgColor]
                    if let gg = CGGradient(colorsSpace: rgbColorSpace, colors: glintCols as CFArray, locations: [0, 1]) {
                        let gp = CGPoint(x: bx, y: refY + refH * 0.5)
                        ctx.drawRadialGradient(gg, startCenter: gp, startRadius: 0.5, endCenter: gp, endRadius: 5.5 + t * 5.0, options: [])
                    }
                }
            }
        }
        ctx.restoreGState()

        // Precompute road-name side so night streetlights never collide with the street name text
        let rawRoadName = snap.currentRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        let roadNameRightShoulder = (w - laneX(index: CGFloat(laneCount), at: 0.50)) >= laneX(index: 0, at: 0.50)
        let avoidLightSide: Int? = rawRoadName.isEmpty ? nil : (roadNameRightShoulder ? 1 : -1)

        // 6D. Scrolling Highway Streetlights with warm amber asphalt light pools (Night/Dark mode)
        if isNightGlow && !isHudMirrorMode {
            drawHighwayStreetlights(
                ctx: ctx,
                canvasWidth: w,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                laneCount: laneCount,
                avoidSide: avoidLightSide,
                laneX: laneX
            )
        }

        // 7. Atmospheric Distant Ridge / Skyline + Luminous Horizon Mist
        if !isHudMirrorMode {
            ctx.saveGState()
            let ridgePath = UIBezierPath()
            ridgePath.move(to: CGPoint(x: 0, y: horizonY))
            let ridgePts: [(CGFloat, CGFloat)] = [
                (0.00, 12), (0.08, 18), (0.16, 10), (0.24, 24), (0.31, 14),
                (0.39, 8), (0.47, 15), (0.55, 7), (0.64, 19), (0.72, 11),
                (0.81, 22), (0.90, 13), (1.00, 16)
            ]
            for (fx, fh) in ridgePts {
                ridgePath.addLine(to: CGPoint(x: w * fx, y: horizonY - fh * (isLandscape ? 0.8 : 1.0)))
            }
            ridgePath.addLine(to: CGPoint(x: w, y: horizonY))
            ridgePath.close()
            ctx.setFillColor(
                (isNightGlow
                    ? UIColor(red: 15/255, green: 27/255, blue: 48/255, alpha: 0.72)
                    : UIColor(red: 184/255, green: 201/255, blue: 221/255, alpha: 0.55)).cgColor
            )
            ctx.addPath(ridgePath.cgPath)
            ctx.fillPath()
            if isNightGlow {
                let skylineLights: [(CGFloat, CGFloat, Bool)] = [
                    (0.06, 6, true), (0.09, 11, false), (0.12, 5, true),
                    (0.22, 13, true), (0.25, 8, false), (0.28, 16, true),
                    (0.35, 7, false), (0.45, 9, true), (0.48, 5, false),
                    (0.62, 11, true), (0.66, 7, false), (0.79, 14, true),
                    (0.83, 8, false), (0.91, 9, true)
                ]
                for (fx, fh, warm) in skylineLights {
                    let flicker = 0.45 + 0.30 * sin(ambientPhase * 0.7 + fx * 31.0)
                    let col = warm
                        ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: flicker)
                        : UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: flicker * 0.85)
                    ctx.setFillColor(col.cgColor)
                    ctx.fill(CGRect(x: w * fx, y: horizonY - fh * (isLandscape ? 0.8 : 1.0), width: 2.0, height: 1.8))
                }
            }
            ctx.setStrokeColor(
                (isNightGlow
                    ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.35)
                    : UIColor.white.withAlphaComponent(0.70)).cgColor
            )
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: 0, y: horizonY))
            ctx.addLine(to: CGPoint(x: w, y: horizonY))
            ctx.strokePath()
            ctx.restoreGState()
        }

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

        // 7A. 3D Perspective Roadside Street Name (hugs outer curb, clear of streetlight poles)
        if !rawRoadName.isEmpty {
            let displayRoad = rawRoadName.count > 28 ? String(rawRoadName.prefix(27)) + "…" : rawRoadName
            let useRightShoulder = roadNameRightShoulder

            // Hug cleanly right beside the outer curb line so text never hits outer streetlights
            let shoulderOffset: CGFloat = 0.11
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

        // 8. True-Aspect-Ratio Compact Ego Car (with real GPS pitch squat/dive & Matrix LED headlights)
        let egoY = horizonY + roadSpanY * egoT + displayPitchOffset
        let egoCenterX = laneCenterX(lane: egoLaneIndex, at: egoT)
        let egoLaneW = singleLaneWidth(at: egoT)
        let egoAspect: CGFloat = egoCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.18
        let egoW = min(egoLaneW * 0.48, isLandscape ? 68 : 84)
        let egoH = egoW * egoAspect

        drawEgoHeadlights(
            ctx: ctx,
            egoCenterX: egoCenterX,
            egoY: egoY,
            egoW: egoW,
            egoH: egoH,
            egoLaneW: egoLaneW,
            horizonY: horizonY,
            lowBeamAlpha: displayLowBeamAlpha,
            highBeamAlpha: displayHighBeamAlpha,
            curvature: displayCurvature
        )

        // 9. Real AI-Detected Vehicles (Closest 1 per lane, silky 60fps fade/glide)
        var renderedLeadMarker: (t: CGFloat, y: CGFloat, meters: Int, alpha: CGFloat)? = nil
        if !renderVehicles.isEmpty {
            let leadAspect: CGFloat = 1.22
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

                // True upright 1-point perspective (NO crooked side tilt — bumpers stay horizontal!)
                let perspectiveSkew = max(-1.0, min(1.0, (centerX - carX) / max(115.0, w * 0.46)))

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
                ctx.rotate(by: displayCurvature * 0.025)
                switch car.vehicleType {
                case .car:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.32)
                    draw3DUnifiedSedan(ctx: ctx, rect: localRect, perspectiveSkew: perspectiveSkew, isEgo: false)
                case .motorbike, .bicycle:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.30)
                    draw3DMotorbike(ctx: ctx, rect: localRect, isBicycle: car.vehicleType == .bicycle)
                case .truck:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.38)
                    draw3DTruck(ctx: ctx, rect: localRect, perspectiveSkew: perspectiveSkew)
                case .bus:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.38)
                    draw3DBus(ctx: ctx, rect: localRect, perspectiveSkew: perspectiveSkew)
                }
                if car.isBraking {
                    drawBrakeLightGlow(ctx: ctx, rect: localRect, kind: car.vehicleType)
                } else if isNightGlow || displayLowBeamAlpha > 0.25 {
                    drawNightTailLights(ctx: ctx, rect: localRect, kind: car.vehicleType)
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

        // 10. Studio 3D Ego Vehicle (matches selected Sedan / SUV / Pickup / Motorbike + auto turn signals)
        let egoStyle: EgoVehicleBodyStyle = isMotorbike ? .motorbike : VehicleProfileStore.shared.selectedPreset.bodyStyle
        let egoRect = CGRect(x: egoCenterX - egoW * 0.5, y: egoY - egoH * 0.5, width: egoW, height: egoH)
        if AppTheme.nightAntiGlareDimming && isNightGlow && !isHudMirrorMode {
            ctx.saveGState()
            let veilAlpha: CGFloat = snap.isNightVisionActive ? 0.22 : 0.12
            ctx.setFillColor(UIColor(red: 4/255, green: 8/255, blue: 18/255, alpha: veilAlpha).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: horizonY + roadSpanY * 0.16))
            ctx.restoreGState()
        }
        if !isHudMirrorMode {
            ctx.saveGState()
            let isBrkAura = displayEgoBrakeGlow > 0.10
            let breath = 0.16 + 0.08 * (0.5 + 0.5 * sin(ambientPhase * 1.4))
            let auraBase = isBrkAura
                ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.36 * displayEgoBrakeGlow)
                : (isDanger
                    ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: breath + 0.10)
                    : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: isNightGlow ? (breath + 0.06) : (breath * 0.72)))
            let auraCols: [CGColor] = [auraBase.cgColor, auraBase.withAlphaComponent(0.0).cgColor]
            if let ag = CGGradient(colorsSpace: rgbColorSpace, colors: auraCols as CFArray, locations: [0, 1]) {
                ctx.setBlendMode(.screen)
                ctx.translateBy(x: egoCenterX, y: egoY + egoH * 0.06)
                ctx.scaleBy(x: max(0.05, (egoW * 0.92) / 100.0), y: max(0.05, (egoH * 0.62) / 100.0))
                ctx.drawRadialGradient(ag, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
            }
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.42).cgColor)
        ctx.fillEllipse(in: CGRect(x: egoRect.minX + egoW * 0.12, y: egoRect.maxY - egoH * 0.14, width: egoW * 0.76, height: egoH * 0.16))
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: egoRect.midX, y: egoRect.midY)
        ctx.rotate(by: displayCurvature * 0.03)
        let localEgoRect: CGRect
        switch egoStyle {
        case .sedan:
            let sedH = egoW * 1.22
            localEgoRect = CGRect(x: -egoW * 0.5, y: -sedH * 0.5, width: egoW, height: sedH)
            draw3DUnifiedSedan(ctx: ctx, rect: localEgoRect, perspectiveSkew: 0, isEgo: true)
        case .suv:
            let suvW = egoW * 1.06
            let suvH = egoH * 1.04
            localEgoRect = CGRect(x: -suvW * 0.5, y: -suvH * 0.5, width: suvW, height: suvH)
            draw3DEgoSUV(ctx: ctx, rect: localEgoRect)
        case .pickup:
            let pkW = egoW * 1.08
            let pkH = egoH * 1.12
            localEgoRect = CGRect(x: -pkW * 0.5, y: -pkH * 0.5, width: pkW, height: pkH)
            draw3DEgoPickup(ctx: ctx, rect: localEgoRect)
        case .motorbike:
            let mbW = max(24, egoW * 0.48)
            let mbH = mbW * 1.50
            localEgoRect = CGRect(x: -mbW * 0.5, y: -mbH * 0.5, width: mbW, height: mbH)
            draw3DEgoMotorbike(ctx: ctx, rect: localEgoRect)
        }
        drawEgoRearLights(
            ctx: ctx,
            localRect: localEgoRect,
            nightAlpha: max(isNightGlow ? 0.55 : 0.0, displayLowBeamAlpha * 0.72),
            brakeGlow: displayEgoBrakeGlow,
            isHardBraking: snap.egoHardBraking
        )
        if snap.navTurnDirection != 0, let d = snap.navTurnDistanceMeters, d <= 220 {
            drawEgoTurnSignals(ctx: ctx, localRect: localEgoRect, direction: snap.navTurnDirection)
        }
        ctx.restoreGState()

        // 10B. 3D Overhead Traffic Light Gantry & Highway Directional Gantry (Giá long môn)
        let hasGantryBoards = snap.aiCameraActive && !snap.detectedGantryBoards.isEmpty
        let hasGantry = snap.aiCameraActive && (snap.aiTrafficLightState != nil || hasGantryBoards)
        if hasGantryBoards {
            let gantryLeftX = max(22, laneX(index: 0, at: 0.06) - 18)
            let gantryRightX = min(w - 22, laneX(index: CGFloat(laneCount), at: 0.06) + 18)
            let gantryY = max(topInset + 38, horizonY - 12)
            draw3DOverheadGantry(
                ctx: ctx,
                leftX: gantryLeftX,
                rightX: gantryRightX,
                beamY: gantryY,
                groundY: horizonY + 8,
                boards: snap.detectedGantryBoards,
                isLandscape: isLandscape
            )
        } else if snap.aiCameraActive, let tlState = snap.aiTrafficLightState {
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

        // 10D. Frameless Closest-Vehicle Distance Number (directly under Mini Map, NO pill frame!)
        if let info = leadSkyInfo {
            let distText: String
            if let ttc = info.ttc, ttc <= 4.5 {
                distText = String(format: "%d m • TTC %.1fs", info.meters, ttc)
            } else {
                distText = "\(info.meters) m"
            }
            let bigFont = UIFont.monospacedDigitSystemFont(ofSize: isLandscape ? 19 : 24, weight: .heavy)
            let sh = NSShadow()
            sh.shadowColor = UIColor.black.withAlphaComponent(isDark ? 0.65 : 0.25)
            sh.shadowBlurRadius = 6
            sh.shadowOffset = CGSize(width: 0, height: 1.5)
            let textColor = (snap.fcwWarning || isTooClose)
                ? info.color
                : (isDark ? UIColor.white : UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: bigFont,
                .foregroundColor: textColor,
                .shadow: sh
            ]
            let sz = (distText as NSString).size(withAttributes: attrs)
            let skyTop = topInset + 4
            let skyBottom = hasGantry ? (horizonY - 38) : (horizonY - 10)
            let distY = max(skyTop, min(skyBottom - sz.height, skyTop + 2))
            let distRect = CGRect(x: centerX - sz.width * 0.5, y: distY, width: sz.width, height: sz.height)

            ctx.saveGState()
            ctx.setAlpha(info.alpha)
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

    /// Sky liveliness: twinkling starfield + horizon glow at night, or gentle drifting clouds by day
    private func drawSkyAtmosphere(
        ctx: CGContext,
        width w: CGFloat,
        horizonY: CGFloat,
        centerX: CGFloat,
        isNightGlow: Bool,
        highBeamAlpha: CGFloat
    ) {
        ctx.saveGState()
        if isNightGlow {
            // Soft luminous horizon glow behind the vanishing point
            let auraAlpha = min(0.32, 0.18 + highBeamAlpha * 0.09)
            let auraCols: [CGColor] = [
                UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: auraAlpha).cgColor,
                UIColor(red: 30/255, green: 58/255, blue: 138/255, alpha: auraAlpha * 0.45).cgColor,
                UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.0).cgColor
            ]
            if let hg = CGGradient(colorsSpace: rgbColorSpace, colors: auraCols as CFArray, locations: [0, 0.48, 1]) {
                let r = max(160, w * 0.44)
                ctx.drawRadialGradient(hg, startCenter: CGPoint(x: centerX, y: horizonY), startRadius: 4, endCenter: CGPoint(x: centerX, y: horizonY), endRadius: r, options: [])
            }

            // 24 deterministic twinkling stars above the skyline ridge
            let stars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0.07, 0.18, 1.3, 0.2), (0.14, 0.34, 1.0, 1.4), (0.19, 0.12, 1.5, 2.7),
                (0.26, 0.45, 1.1, 0.9), (0.31, 0.22, 1.4, 3.8), (0.37, 0.56, 0.9, 2.1),
                (0.42, 0.15, 1.2, 4.5), (0.48, 0.38, 1.0, 0.5), (0.53, 0.24, 1.6, 3.1),
                (0.58, 0.51, 1.0, 1.9), (0.64, 0.16, 1.3, 5.2), (0.69, 0.39, 1.1, 2.6),
                (0.75, 0.20, 1.4, 0.8), (0.81, 0.48, 1.0, 4.1), (0.87, 0.14, 1.5, 1.7),
                (0.92, 0.35, 1.1, 3.4), (0.11, 0.62, 0.9, 2.9), (0.23, 0.68, 1.0, 0.4),
                (0.39, 0.72, 0.8, 4.9), (0.55, 0.66, 0.9, 1.1), (0.72, 0.64, 1.0, 3.6),
                (0.84, 0.71, 0.9, 2.3), (0.95, 0.59, 1.0, 5.7), (0.04, 0.47, 1.1, 4.0)
            ]
            for (fx, fy, rad, seed) in stars {
                let twinkle = 0.25 + 0.62 * (0.5 + 0.5 * sin(ambientPhase * (0.9 + seed * 0.08) + seed))
                ctx.setFillColor(UIColor(red: 226/255, green: 238/255, blue: 255/255, alpha: twinkle).cgColor)
                let sx = w * fx
                let sy = max(8, horizonY * fy)
                ctx.fillEllipse(in: CGRect(x: sx - rad, y: sy - rad, width: rad * 2, height: rad * 2))
            }
        } else {
            // Subtle sunlit horizon haze + 3 drifting translucent clouds by day
            let sunCols: [CGColor] = [
                UIColor(red: 255/255, green: 251/255, blue: 235/255, alpha: 0.45).cgColor,
                UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.0).cgColor
            ]
            if let sg = CGGradient(colorsSpace: rgbColorSpace, colors: sunCols as CFArray, locations: [0, 1]) {
                let r = max(140, w * 0.42)
                ctx.drawRadialGradient(sg, startCenter: CGPoint(x: centerX, y: horizonY), startRadius: 4, endCenter: CGPoint(x: centerX, y: horizonY), endRadius: r, options: [])
            }
            let drift = (ambientPhase * 4.5).truncatingRemainder(dividingBy: w + 180)
            let clouds: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0.18, 0.30, 56, 12), (0.62, 0.22, 68, 14), (0.86, 0.44, 48, 10)
            ]
            for (fx, fy, cw, ch) in clouds {
                let cx = ((w * fx + drift).truncatingRemainder(dividingBy: w + 180)) - 90
                let cy = max(18, horizonY * fy)
                ctx.setFillColor(UIColor.white.withAlphaComponent(0.32).cgColor)
                ctx.fillEllipse(in: CGRect(x: cx - cw * 0.5, y: cy - ch * 0.5, width: cw, height: ch))
                ctx.fillEllipse(in: CGRect(x: cx - cw * 0.25, y: cy - ch * 0.85, width: cw * 0.55, height: ch * 1.1))
            }
        }
        ctx.restoreGState()
    }

    /// Subtle translucent forward cruise/radar pulse chevrons gliding upward inside the ego lane
    private func drawCruiseRadarChevrons(
        ctx: CGContext,
        horizonY: CGFloat,
        roadSpanY: CGFloat,
        egoLaneIndex: Int,
        startT: CGFloat,
        endT: CGFloat,
        tint: UIColor,
        laneX: (CGFloat, CGFloat) -> CGFloat
    ) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let span = max(0.05, startT - endT)
        let count = 3
        for i in 0..<count {
            let progress = (cruiseWavePhase + CGFloat(i) / CGFloat(count)).truncatingRemainder(dividingBy: 1.0)
            let t = startT - progress * span
            let tipT = max(0.04, t - 0.030 * (0.5 + t * 0.7))
            let yBase = horizonY + roadSpanY * t
            let yTip = horizonY + roadSpanY * tipT
            let leftX = laneX(CGFloat(egoLaneIndex) + 0.24, t)
            let rightX = laneX(CGFloat(egoLaneIndex + 1) - 0.24, t)
            let midX = laneX(CGFloat(egoLaneIndex) + 0.50, tipT)

            let fadeIn = min(1.0, progress / 0.20)
            let fadeOut = min(1.0, (1.0 - progress) / 0.30)
            let alpha = 0.28 * fadeIn * fadeOut
            guard alpha > 0.02 else { continue }

            ctx.setStrokeColor(tint.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(max(1.4, 1.2 + t * 2.2))
            ctx.move(to: CGPoint(x: leftX, y: yBase))
            ctx.addLine(to: CGPoint(x: midX, y: yTip))
            ctx.addLine(to: CGPoint(x: rightX, y: yBase))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 3D In-Lane Navigation Highlight & Curved Turn Arrow painted on ADAS 3D road when approaching maneuver (<= 250m)
    private func draw3DNavigationGuidance(
        ctx: CGContext,
        horizonY: CGFloat,
        roadSpanY: CGFloat,
        laneCount: Int,
        egoLaneIndex: Int,
        direction: Int,
        laneX: (CGFloat, CGFloat) -> CGFloat
    ) {
        let targetLane = direction < 0 ? 0 : (laneCount - 1)
        let pulse = 0.20 + 0.12 * (0.5 + 0.5 * sin(ambientPhase * 3.8))
        let navColor = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: pulse)

        // Pulsing emerald-cyan target lane ribbon
        let path = UIBezierPath()
        path.move(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.06, 0.08), y: horizonY + roadSpanY * 0.08))
        path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane + 1) - 0.06, 0.08), y: horizonY + roadSpanY * 0.08))
        path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane + 1) - 0.06, 0.85), y: horizonY + roadSpanY * 0.85))
        path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.06, 0.85), y: horizonY + roadSpanY * 0.85))
        path.close()
        ctx.saveGState()
        ctx.setFillColor(navColor.cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()

        // Bold glowing curved 3D turn arrow bending from ego lane into exit/turn direction
        let startT: CGFloat = 0.54
        let midT: CGFloat = 0.34
        let dirSign: CGFloat = direction < 0 ? -1.0 : 1.0
        let sx = laneX(CGFloat(egoLaneIndex) + 0.5, startT)
        let sy = horizonY + roadSpanY * startT
        let mx = laneX(CGFloat(egoLaneIndex) + 0.5, midT)
        let my = horizonY + roadSpanY * midT
        let ex = mx + dirSign * 44.0
        let ey = my - 10.0

        ctx.setStrokeColor(UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.90).cgColor)
        ctx.setLineWidth(7.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: sx, y: sy))
        ctx.addQuadCurve(to: CGPoint(x: ex, y: ey), control: CGPoint(x: mx, y: my - 4))
        ctx.strokePath()

        // Arrowhead
        ctx.setFillColor(UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.98).cgColor)
        let tip = CGPoint(x: ex + dirSign * 14, y: ey - 2)
        let wing1 = CGPoint(x: ex - dirSign * 4, y: ey - 13)
        let wing2 = CGPoint(x: ex - dirSign * 2, y: ey + 11)
        ctx.beginPath()
        ctx.move(to: tip)
        ctx.addLine(to: wing1)
        ctx.addLine(to: wing2)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Auto 2Hz blinking amber turn signal LED blooms on Ego Car when approaching a turn (<= 220m)
    private func drawEgoTurnSignals(ctx: CGContext, localRect: CGRect, direction: Int) {
        let blinkOn = sin(ambientPhase * 7.5) > 0
        guard blinkOn else { return }
        let sideX: CGFloat = direction < 0 ? (localRect.minX + localRect.width * 0.14) : (localRect.maxX - localRect.width * 0.14)
        let rearPt = CGPoint(x: sideX, y: localRect.minY + localRect.height * 0.72)
        let frontPt = CGPoint(x: sideX, y: localRect.minY + localRect.height * 0.14)
        let cols: [CGColor] = [
            UIColor(red: 253/255, green: 224/255, blue: 71/255, alpha: 0.98).cgColor,
            UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.55).cgColor,
            UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.0).cgColor
        ]
        guard let g = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 0.42, 1]) else { return }
        ctx.saveGState()
        ctx.setBlendMode(.screen)
        let r = max(10, localRect.width * 0.22)
        ctx.drawRadialGradient(g, startCenter: rearPt, startRadius: 1, endCenter: rearPt, endRadius: r, options: [])
        ctx.drawRadialGradient(g, startCenter: frontPt, startRadius: 1, endCenter: frontPt, endRadius: r * 0.75, options: [])
        ctx.restoreGState()
    }

    /// Crisp upright 1-point perspective matte-3D sedan matching `draw3DTruck` & `draw3DBus`
    /// (used uniformly for BOTH Ego Car and Lead/Side sedans — zero crooked angle or raster mismatch!)
    private func draw3DUnifiedSedan(ctx: CGContext, rect: CGRect, perspectiveSkew: CGFloat, isEgo: Bool) {
        let w = rect.width
        let h = rect.height
        let bodyRect = CGRect(x: rect.minX + w * 0.05, y: rect.minY + h * 0.42, width: w * 0.90, height: h * 0.42)
        let roofDepthY = -h * 0.24
        let sideDepthX = perspectiveSkew * w * 0.24

        let bodyBase = isEgo
            ? UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1)
            : UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1)
        let bodySide = isEgo
            ? UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1)
            : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1)
        let roofFill = isEgo
            ? UIColor.white
            : UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1)
        let glassFill = UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.94)
        let trimStroke = UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.72)

        ctx.saveGState()

        // Horizontal grounded tires
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1).cgColor)
        let wheelW = w * 0.17
        let wheelH = h * 0.18
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.maxY - wheelH - h * 0.04, width: wheelW, height: wheelH), cornerRadius: 2.5).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.08 - wheelW, y: rect.maxY - wheelH - h * 0.04, width: wheelW, height: wheelH), cornerRadius: 2.5).cgPath)
        ctx.fillPath()

        // Receding inner side door + tinted side window for side-lane sedans (true 1-point perspective!)
        if abs(sideDepthX) > 1.2 {
            let sidePath = UIBezierPath()
            let winPath = UIBezierPath()
            if sideDepthX > 0 {
                let fx = bodyRect.maxX - abs(sideDepthX) * 0.70
                sidePath.move(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY - h * 0.12))
                sidePath.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY))
                sidePath.addLine(to: CGPoint(x: fx, y: bodyRect.maxY + roofDepthY * 0.62))
                sidePath.addLine(to: CGPoint(x: fx, y: bodyRect.minY + roofDepthY * 0.90))
                sidePath.close()

                winPath.move(to: CGPoint(x: bodyRect.maxX - 1.5, y: bodyRect.minY - h * 0.04))
                winPath.addLine(to: CGPoint(x: bodyRect.maxX - 1.5, y: bodyRect.minY + h * 0.08))
                winPath.addLine(to: CGPoint(x: fx + 1.0, y: bodyRect.minY + roofDepthY * 0.55))
                winPath.addLine(to: CGPoint(x: fx + 1.0, y: bodyRect.minY + roofDepthY * 0.85))
                winPath.close()
            } else {
                let fx = bodyRect.minX + abs(sideDepthX) * 0.70
                sidePath.move(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY - h * 0.12))
                sidePath.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY))
                sidePath.addLine(to: CGPoint(x: fx, y: bodyRect.maxY + roofDepthY * 0.62))
                sidePath.addLine(to: CGPoint(x: fx, y: bodyRect.minY + roofDepthY * 0.90))
                sidePath.close()

                winPath.move(to: CGPoint(x: bodyRect.minX + 1.5, y: bodyRect.minY - h * 0.04))
                winPath.addLine(to: CGPoint(x: bodyRect.minX + 1.5, y: bodyRect.minY + h * 0.08))
                winPath.addLine(to: CGPoint(x: fx - 1.0, y: bodyRect.minY + roofDepthY * 0.55))
                winPath.addLine(to: CGPoint(x: fx - 1.0, y: bodyRect.minY + roofDepthY * 0.85))
                winPath.close()
            }
            ctx.setFillColor(bodySide.cgColor)
            ctx.addPath(sidePath.cgPath)
            ctx.fillPath()
            ctx.setFillColor(glassFill.cgColor)
            ctx.addPath(winPath.cgPath)
            ctx.fillPath()
        }

        // Side mirrors
        ctx.setFillColor(bodyBase.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.01, y: rect.minY + h * 0.36, width: w * 0.11, height: h * 0.065), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.12, y: rect.minY + h * 0.36, width: w * 0.11, height: h * 0.065), cornerRadius: 2).cgPath)
        ctx.fillPath()

        // Foreshortened roof deck angled smoothly toward vanishing point
        let rs = sideDepthX * 0.38
        let roofPath = UIBezierPath()
        roofPath.move(to: CGPoint(x: rect.minX + w * 0.18 + rs, y: rect.minY + h * 0.12))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.18 + rs, y: rect.minY + h * 0.12))
        roofPath.addLine(to: CGPoint(x: rect.maxX - w * 0.12, y: rect.minY + h * 0.34))
        roofPath.addLine(to: CGPoint(x: rect.minX + w * 0.12, y: rect.minY + h * 0.34))
        roofPath.close()
        ctx.setFillColor(roofFill.cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(trimStroke.cgColor)
        ctx.setLineWidth(0.9)
        ctx.addPath(roofPath.cgPath)
        ctx.strokePath()

        // Slanted panoramic rear windshield
        let glassPath = UIBezierPath()
        glassPath.move(to: CGPoint(x: rect.minX + w * 0.15, y: rect.minY + h * 0.33))
        glassPath.addLine(to: CGPoint(x: rect.maxX - w * 0.15, y: rect.minY + h * 0.33))
        glassPath.addLine(to: CGPoint(x: rect.maxX - w * 0.10, y: rect.minY + h * 0.49))
        glassPath.addLine(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.49))
        glassPath.close()
        ctx.setFillColor(glassFill.cgColor)
        ctx.addPath(glassPath.cgPath)
        ctx.fillPath()

        // Sculpted upright rear trunk & fender body
        ctx.setFillColor(bodyBase.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bodyRect, cornerRadius: w * 0.12).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(trimStroke.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(UIBezierPath(roundedRect: bodyRect, cornerRadius: w * 0.12).cgPath)
        ctx.strokePath()

        // Subtle rear trunk highlight crease
        ctx.setFillColor(UIColor.white.withAlphaComponent(isEgo ? 0.55 : 0.30).cgColor)
        ctx.fill(CGRect(x: bodyRect.minX + w * 0.12, y: bodyRect.minY + h * 0.04, width: bodyRect.width - w * 0.24, height: max(2.0, h * 0.04)))

        // Dark horizontal lower rear diffuser/bumper
        let bumperRect = CGRect(x: bodyRect.minX + w * 0.04, y: bodyRect.maxY - h * 0.09, width: bodyRect.width - w * 0.08, height: h * 0.10)
        ctx.setFillColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bumperRect, cornerRadius: 2.5).cgPath)
        ctx.fillPath()

        // Sleek horizontal LED taillights
        let tlW = w * 0.22
        let tlH = max(3.0, h * 0.055)
        let tlY = bodyRect.minY + h * 0.20
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.96).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: bodyRect.minX + 3.5, y: tlY, width: tlW, height: tlH), cornerRadius: 1.8).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: bodyRect.maxX - 3.5 - tlW, y: tlY, width: tlW, height: tlH), cornerRadius: 1.8).cgPath)
        ctx.fillPath()

        // Thin horizontal lightbar center line on Ego Car
        if isEgo {
            ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.45).cgColor)
            ctx.fill(CGRect(x: bodyRect.minX + tlW + 3, y: tlY + tlH * 0.35, width: bodyRect.width - (tlW + 3) * 2, height: max(1.2, tlH * 0.30)))
        }

        // Crisp license plate recess
        let plateW = w * 0.24
        let plateH = max(3.0, h * 0.055)
        ctx.setFillColor(UIColor.white.withAlphaComponent(0.90).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.midX - plateW * 0.5, y: tlY + tlH + h * 0.025, width: plateW, height: plateH), cornerRadius: 1.0).cgPath)
        ctx.fillPath()

        ctx.restoreGState()
    }

    /// Studio pearl-white elevated SUV 3D Ego model (Mazda CX-8 style)
    private func draw3DEgoSUV(ctx: CGContext, rect: CGRect) {
        let w = rect.width, h = rect.height
        ctx.saveGState()
        // Tires
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.04, y: rect.maxY - h * 0.28, width: w * 0.16, height: h * 0.24), cornerRadius: 3).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.20, y: rect.maxY - h * 0.28, width: w * 0.16, height: h * 0.24), cornerRadius: 3).cgPath)
        ctx.fillPath()
        // Wide pearl SUV body
        ctx.setFillColor(UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.05, y: rect.minY + h * 0.05, width: w * 0.90, height: h * 0.85), cornerRadius: w * 0.19).cgPath)
        ctx.fillPath()
        // Rear glass + elevated roof + dual roof rails
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.92).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.15, y: rect.minY + h * 0.36, width: w * 0.70, height: h * 0.22), cornerRadius: 5).cgPath)
        ctx.fillPath()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.16, y: rect.minY + h * 0.12, width: w * 0.68, height: h * 0.32), cornerRadius: 7).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.85).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.14))
        ctx.addLine(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.42))
        ctx.move(to: CGPoint(x: rect.maxX - w * 0.22, y: rect.minY + h * 0.14))
        ctx.addLine(to: CGPoint(x: rect.maxX - w * 0.22, y: rect.minY + h * 0.42))
        ctx.strokePath()
        // LED rear lightbar
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.92).cgColor)
        ctx.fill(CGRect(x: rect.minX + w * 0.14, y: rect.minY + h * 0.70, width: w * 0.72, height: max(3, h * 0.05)))
        ctx.restoreGState()
    }

    /// Studio pearl-white/titanium Pickup 3D Ego model (Ford Ranger XLS style)
    private func draw3DEgoPickup(ctx: CGContext, rect: CGRect) {
        let w = rect.width, h = rect.height
        ctx.saveGState()
        // Muscular tires
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.02, y: rect.maxY - h * 0.26, width: w * 0.18, height: h * 0.22), cornerRadius: 3).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.20, y: rect.maxY - h * 0.26, width: w * 0.18, height: h * 0.22), cornerRadius: 3).cgPath)
        ctx.fillPath()
        // Body shell
        ctx.setFillColor(UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.06, y: rect.minY + h * 0.04, width: w * 0.88, height: h * 0.88), cornerRadius: w * 0.14).cgPath)
        ctx.fillPath()
        // Cab roof + rear cab window
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.13, y: rect.minY + h * 0.12, width: w * 0.74, height: h * 0.26), cornerRadius: 6).cgPath)
        ctx.fillPath()
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.92).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.16, y: rect.minY + h * 0.36, width: w * 0.68, height: h * 0.08), cornerRadius: 2).cgPath)
        ctx.fillPath()
        // Dark open cargo bed + metallic sport bar
        let bed = CGRect(x: rect.minX + w * 0.13, y: rect.minY + h * 0.46, width: w * 0.74, height: h * 0.32)
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.95).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bed, cornerRadius: 3).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.4)
        ctx.move(to: CGPoint(x: bed.minX + 3, y: bed.minY + 4))
        ctx.addLine(to: CGPoint(x: bed.maxX - 3, y: bed.minY + 4))
        ctx.strokePath()
        // Vertical Ranger taillights
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.95).cgColor)
        ctx.fill(CGRect(x: rect.minX + w * 0.09, y: rect.minY + h * 0.64, width: w * 0.10, height: h * 0.16))
        ctx.fill(CGRect(x: rect.maxX - w * 0.19, y: rect.minY + h * 0.64, width: w * 0.10, height: h * 0.16))
        ctx.restoreGState()
    }

    /// Crisp 3D white-and-cyan sport motorbike/scooter Ego model
    private func draw3DEgoMotorbike(ctx: CGContext, rect: CGRect) {
        draw3DMotorbike(ctx: ctx, rect: rect, isBicycle: false)
    }

    /// 3D Overhead Highway Gantry (Giá long môn) displaying scanned Vietnamese blue/green lane & exit boards
    private func draw3DOverheadGantry(
        ctx: CGContext,
        leftX: CGFloat,
        rightX: CGFloat,
        beamY: CGFloat,
        groundY: CGFloat,
        boards: [DetectedGantrySign],
        isLandscape: Bool
    ) {
        let span = max(120, rightX - leftX)
        ctx.saveGState()
        // Metallic side pillars & horizontal truss crossbar
        ctx.setStrokeColor(UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 0.90).cgColor)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: leftX, y: groundY))
        ctx.addLine(to: CGPoint(x: leftX, y: beamY))
        ctx.addLine(to: CGPoint(x: rightX, y: beamY))
        ctx.addLine(to: CGPoint(x: rightX, y: groundY))
        ctx.strokePath()

        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.72).cgColor)
        ctx.setLineWidth(1.2)
        ctx.move(to: CGPoint(x: leftX, y: beamY + 4))
        ctx.addLine(to: CGPoint(x: rightX, y: beamY + 4))
        ctx.strokePath()

        let sorted = boards.sorted { $0.slot < $1.slot }.prefix(3)
        let panelCount = max(1, sorted.count)
        let panelW = min(span / CGFloat(panelCount) - 8, isLandscape ? 88 : 96)
        let panelH: CGFloat = isLandscape ? 22 : 26
        let font = UIFont.systemFont(ofSize: isLandscape ? 8.5 : 9.5, weight: .bold)

        for board in sorted {
            let slotFrac: CGFloat = board.slot < 0 ? 0.20 : (board.slot > 0 ? 0.80 : 0.50)
            let cx = leftX + span * slotFrac
            let rect = CGRect(x: cx - panelW * 0.5, y: beamY - panelH * 0.62, width: panelW, height: panelH)
            let bg = board.isExpresswayGreen
                ? UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.96)
                : UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 0.96)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 3.5)
            ctx.setFillColor(bg.cgColor)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.3)
            ctx.addPath(path.cgPath)
            ctx.drawPath(using: .fillStroke)

            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            pStyle.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.white,
                .paragraphStyle: pStyle
            ]
            let sz = (board.title as NSString).size(withAttributes: attrs)
            let txRect = CGRect(x: rect.minX + 3, y: rect.midY - sz.height * 0.5, width: rect.width - 6, height: sz.height)
            (board.title as NSString).draw(in: txRect, withAttributes: attrs)
        }
        ctx.restoreGState()
    }

    /// Scrolling curved highway streetlights casting warm amber light pools onto outer asphalt edges (Night)
    private func drawHighwayStreetlights(
        ctx: CGContext,
        canvasWidth w: CGFloat,
        horizonY: CGFloat,
        roadSpanY: CGFloat,
        laneCount: Int,
        avoidSide: Int?,
        laneX: (CGFloat, CGFloat) -> CGFloat
    ) {
        let poleCount = 4
        for i in 0..<poleCount {
            let raw = (CGFloat(i) + scrollPhase).truncatingRemainder(dividingBy: CGFloat(poleCount)) / CGFloat(poleCount)
            let t = raw * raw
            if t < 0.05 || t > 0.96 { continue }
            let alpha = min(0.88, 0.20 + t * 0.70)
            let groundY = horizonY + roadSpanY * t
            let poleH = 22.0 + t * 76.0
            let armLen = 8.0 + t * 24.0
            let poleW = max(1.3, 1.1 + t * 2.6)

            for isRight in [false, true] {
                let sideId = isRight ? 1 : -1
                if let av = avoidSide, av == sideId && t >= 0.16 && t <= 0.62 {
                    continue
                }
                let sideSlot: CGFloat = isRight ? (CGFloat(laneCount) + 0.34) : -0.34
                let baseX = laneX(sideSlot, t)
                guard baseX > -40 && baseX < w + 40 else { continue }
                let dir: CGFloat = isRight ? -1.0 : 1.0
                let topX = baseX
                let topY = groundY - poleH
                let headX = baseX + dir * armLen
                let headY = topY - poleH * 0.06

                // Warm amber light pool cast across outer asphalt shoulder
                ctx.saveGState()
                ctx.setBlendMode(.screen)
                let poolCols: [CGColor] = [
                    UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.14 * alpha).cgColor,
                    UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.0).cgColor
                ]
                if let pg = CGGradient(colorsSpace: rgbColorSpace, colors: poolCols as CFArray, locations: [0, 1]) {
                    ctx.translateBy(x: headX + dir * (6.0 * t), y: groundY)
                    ctx.scaleBy(x: max(0.05, (22.0 + t * 44.0) / 100.0), y: max(0.05, (8.0 + t * 18.0) / 100.0))
                    ctx.drawRadialGradient(pg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
                }
                ctx.restoreGState()

                // Sleek curved metallic mast + overhang arm
                ctx.saveGState()
                ctx.setStrokeColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: alpha).cgColor)
                ctx.setLineWidth(poleW)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: baseX, y: groundY))
                ctx.addLine(to: CGPoint(x: topX, y: topY + poleH * 0.12))
                ctx.addQuadCurve(
                    to: CGPoint(x: headX, y: headY),
                    control: CGPoint(x: topX, y: headY - poleH * 0.03)
                )
                ctx.strokePath()

                // Glowing lamp head bulb halo
                ctx.setBlendMode(.screen)
                let lampCols: [CGColor] = [
                    UIColor(red: 255/255, green: 248/255, blue: 214/255, alpha: 0.92 * alpha).cgColor,
                    UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.40 * alpha).cgColor,
                    UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.0).cgColor
                ]
                if let lg = CGGradient(colorsSpace: rgbColorSpace, colors: lampCols as CFArray, locations: [0, 0.35, 1]) {
                    let pt = CGPoint(x: headX, y: headY)
                    ctx.drawRadialGradient(lg, startCenter: pt, startRadius: 0.5, endCenter: pt, endRadius: 5.5 + t * 14.0, options: [])
                }
                ctx.restoreGState()
            }
        }
    }

    /// Silky continuous volumetric headlights built from elongated overlapping ellipses:
    /// ZERO hard horizontal cut line AND ZERO circular polka-dot spots!
    private func drawEgoHeadlights(
        ctx: CGContext,
        egoCenterX: CGFloat,
        egoY: CGFloat,
        egoW: CGFloat,
        egoH: CGFloat,
        egoLaneW: CGFloat,
        horizonY: CGFloat,
        lowBeamAlpha: CGFloat,
        highBeamAlpha: CGFloat,
        curvature: CGFloat
    ) {
        let drlY = egoY - egoH * 0.40
        ctx.saveGState()
        ctx.setBlendMode(.screen)

        // Subtle DRL LED eyebrow glints at front corners
        for sign in [CGFloat(-1), CGFloat(1)] {
            let lx = egoCenterX + sign * egoW * 0.28
            let drlColors: [CGColor] = [
                UIColor(red: 240/255, green: 249/255, blue: 255/255, alpha: 0.72).cgColor,
                UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.0).cgColor
            ]
            if let dGrad = CGGradient(colorsSpace: rgbColorSpace, colors: drlColors as CFArray, locations: [0, 1]) {
                let pt = CGPoint(x: lx, y: drlY)
                ctx.drawRadialGradient(dGrad, startCenter: pt, startRadius: 0.5, endCenter: pt, endRadius: 9, options: [])
            }
        }

        // Low Beam (Cốt): continuous soft road wash + 2 elongated outward ellipses (zero dots, zero cut!)
        if lowBeamAlpha > 0.02 {
            let lowReach = max(120, egoLaneW * 1.56)
            let curveShift = curvature * 26.0

            let carpetCols: [CGColor] = [
                UIColor(red: 255/255, green: 251/255, blue: 235/255, alpha: 0.36 * lowBeamAlpha).cgColor,
                UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 0.16 * lowBeamAlpha).cgColor,
                UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.0).cgColor
            ]
            if let cg = CGGradient(colorsSpace: rgbColorSpace, colors: carpetCols as CFArray, locations: [0, 0.45, 1]) {
                ctx.saveGState()
                ctx.translateBy(x: egoCenterX + curveShift * 0.55, y: drlY - lowReach * 0.55)
                ctx.scaleBy(x: max(0.05, max(egoW * 1.75, egoLaneW * 0.94) / 100.0), y: max(0.05, (lowReach * 0.54) / 100.0))
                ctx.drawRadialGradient(cg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
                ctx.restoreGState()
            }

            let throwCols: [CGColor] = [
                UIColor(red: 255/255, green: 252/255, blue: 240/255, alpha: 0.30 * lowBeamAlpha).cgColor,
                UIColor(red: 186/255, green: 230/255, blue: 253/255, alpha: 0.12 * lowBeamAlpha).cgColor,
                UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.0).cgColor
            ]
            if let tg = CGGradient(colorsSpace: rgbColorSpace, colors: throwCols as CFArray, locations: [0, 0.48, 1]) {
                for sign in [CGFloat(-1), CGFloat(1)] {
                    ctx.saveGState()
                    ctx.translateBy(x: egoCenterX + sign * egoW * 0.30 + curveShift * 0.45, y: drlY - lowReach * 0.42)
                    ctx.rotate(by: sign * 0.11 + curvature * 0.08)
                    ctx.scaleBy(x: max(0.05, (egoW * 0.72) / 100.0), y: max(0.05, (lowReach * 0.41) / 100.0))
                    ctx.drawRadialGradient(tg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
                    ctx.restoreGState()
                }
            }
        }

        // High Beam (Pha): continuous long-range volumetric corridor + twin elongated projector shafts
        if highBeamAlpha > 0.02 {
            let reach = max(210, (drlY - horizonY) * 0.92)
            let curveShift = curvature * 54.0

            let corridorCols: [CGColor] = [
                UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.36 * highBeamAlpha).cgColor,
                UIColor(red: 147/255, green: 197/255, blue: 253/255, alpha: 0.18 * highBeamAlpha).cgColor,
                UIColor(red: 59/255, green: 130/255, blue: 246/255, alpha: 0.0).cgColor
            ]
            if let og = CGGradient(colorsSpace: rgbColorSpace, colors: corridorCols as CFArray, locations: [0, 0.48, 1]) {
                ctx.saveGState()
                ctx.translateBy(x: egoCenterX + curveShift * 0.52, y: drlY - reach * 0.53)
                ctx.scaleBy(x: max(0.05, max(egoW * 1.50, egoLaneW * 0.88) / 100.0), y: max(0.05, (reach * 0.52) / 100.0))
                ctx.drawRadialGradient(og, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
                ctx.restoreGState()
            }

            let shaftCols: [CGColor] = [
                UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.46 * highBeamAlpha).cgColor,
                UIColor(red: 96/255, green: 165/255, blue: 250/255, alpha: 0.18 * highBeamAlpha).cgColor,
                UIColor(red: 59/255, green: 130/255, blue: 246/255, alpha: 0.0).cgColor
            ]
            if let sg = CGGradient(colorsSpace: rgbColorSpace, colors: shaftCols as CFArray, locations: [0, 0.45, 1]) {
                for sign in [CGFloat(-1), CGFloat(1)] {
                    ctx.saveGState()
                    ctx.translateBy(x: egoCenterX + sign * egoW * 0.23 + curveShift * 0.50, y: drlY - reach * 0.48)
                    ctx.rotate(by: -sign * 0.03 + curvature * 0.12)
                    ctx.scaleBy(x: max(0.05, (egoW * 0.44) / 100.0), y: max(0.05, (reach * 0.47) / 100.0))
                    ctx.drawRadialGradient(sg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
                    ctx.restoreGState()

                    let pt = CGPoint(x: egoCenterX + sign * egoW * 0.28, y: drlY)
                    let flareCols: [CGColor] = [
                        UIColor.white.withAlphaComponent(0.90 * highBeamAlpha).cgColor,
                        UIColor(red: 96/255, green: 165/255, blue: 250/255, alpha: 0.30 * highBeamAlpha).cgColor,
                        UIColor(red: 96/255, green: 165/255, blue: 250/255, alpha: 0.0).cgColor
                    ]
                    if let fg = CGGradient(colorsSpace: rgbColorSpace, colors: flareCols as CFArray, locations: [0, 0.35, 1]) {
                        ctx.drawRadialGradient(fg, startCenter: pt, startRadius: 0.5, endCenter: pt, endRadius: 15, options: [])
                    }
                }
            }
        }
        ctx.restoreGState()
    }

    /// Ego Car rear taillights, GPS-triggered twin brake LED blooms, CHMSL 3rd brake bar & red asphalt glow
    private func drawEgoRearLights(
        ctx: CGContext,
        localRect: CGRect,
        nightAlpha: CGFloat,
        brakeGlow: CGFloat,
        isHardBraking: Bool
    ) {
        let w = localRect.width
        let h = localRect.height
        let lampY = localRect.minY + h * 0.72
        let leftPt = CGPoint(x: localRect.minX + w * 0.20, y: lampY)
        let rightPt = CGPoint(x: localRect.maxX - w * 0.20, y: lampY)

        if nightAlpha > 0.04 && brakeGlow < 0.8 {
            ctx.saveGState()
            let dimCols: [CGColor] = [
                UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.52 * nightAlpha).cgColor,
                UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.0).cgColor
            ]
            if let g = CGGradient(colorsSpace: rgbColorSpace, colors: dimCols as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: leftPt, startRadius: 1, endCenter: leftPt, endRadius: w * 0.16, options: [])
                ctx.drawRadialGradient(g, startCenter: rightPt, startRadius: 1, endCenter: rightPt, endRadius: w * 0.16, options: [])
            }
            ctx.restoreGState()
        }

        if brakeGlow > 0.02 {
            let essPulse: CGFloat = isHardBraking ? (0.45 + 0.55 * abs(sin(essFlashPhase))) : 1.0
            let strength = min(1.0, brakeGlow * essPulse)
            ctx.saveGState()

            // Asphalt reflection wash cast directly behind rear bumper
            let washRect = CGRect(x: -w * 0.58, y: localRect.maxY - h * 0.10, width: w * 1.16, height: h * 0.42)
            let washCols: [CGColor] = [
                UIColor(red: 239/255, green: 45/255, blue: 45/255, alpha: 0.42 * strength).cgColor,
                UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.0).cgColor
            ]
            if let wg = CGGradient(colorsSpace: rgbColorSpace, colors: washCols as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(
                    wg,
                    startCenter: CGPoint(x: 0, y: washRect.minY + 4),
                    startRadius: 4,
                    endCenter: CGPoint(x: 0, y: washRect.midY),
                    endRadius: w * 0.62,
                    options: []
                )
            }

            // Twin bright LED brake light blooms
            let bloomCols: [CGColor] = [
                UIColor(red: 255/255, green: 90/255, blue: 90/255, alpha: 0.98 * strength).cgColor,
                UIColor(red: 239/255, green: 40/255, blue: 40/255, alpha: 0.58 * strength).cgColor,
                UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.0).cgColor
            ]
            if let bg = CGGradient(colorsSpace: rgbColorSpace, colors: bloomCols as CFArray, locations: [0, 0.45, 1]) {
                let r = max(12, w * 0.26)
                ctx.drawRadialGradient(bg, startCenter: leftPt, startRadius: 1, endCenter: leftPt, endRadius: r, options: [])
                ctx.drawRadialGradient(bg, startCenter: rightPt, startRadius: 1, endCenter: rightPt, endRadius: r, options: [])
            }

            // Center High-Mount Stop Lamp (CHMSL 3rd brake strip)
            let chmslW = w * 0.30
            let chmslH: CGFloat = 3.5
            let chmslRect = CGRect(x: -chmslW * 0.5, y: localRect.minY + h * 0.56, width: chmslW, height: chmslH)
            ctx.setFillColor(UIColor(red: 255/255, green: 60/255, blue: 60/255, alpha: 0.96 * strength).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: chmslRect, cornerRadius: 1.75).cgPath)
            ctx.fillPath()

            ctx.restoreGState()
        }
    }

    /// Subtle dim-red running taillights on non-braking lead vehicles at night
    private func drawNightTailLights(ctx: CGContext, rect: CGRect, kind: DetectedVehicleType) {
        ctx.saveGState()
        let lampY: CGFloat = (kind == .car) ? (rect.minY + rect.height * 0.68) : (rect.maxY - rect.height * 0.16)
        let r = max(4.0, rect.width * 0.11)
        let cols: [CGColor] = [
            UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.46).cgColor,
            UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.0).cgColor
        ]
        guard let g = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 1]) else {
            ctx.restoreGState()
            return
        }
        if kind == .motorbike || kind == .bicycle {
            let c = CGPoint(x: rect.midX, y: lampY)
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 1, endCenter: c, endRadius: r, options: [])
        } else {
            let lp = CGPoint(x: rect.minX + rect.width * 0.20, y: lampY)
            let rp = CGPoint(x: rect.maxX - rect.width * 0.20, y: lampY)
            ctx.drawRadialGradient(g, startCenter: lp, startRadius: 1, endCenter: lp, endRadius: r, options: [])
            ctx.drawRadialGradient(g, startCenter: rp, startRadius: 1, endCenter: rp, endRadius: r, options: [])
        }
        ctx.restoreGState()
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

    /// Upright 1-point perspective Box / Cargo Truck (flat horizontal bumper + receding inner side wall)
    private func draw3DTruck(ctx: CGContext, rect: CGRect, perspectiveSkew: CGFloat) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height
        let cargoRect = CGRect(x: rect.minX + w * 0.04, y: rect.minY + h * 0.17, width: w * 0.92, height: h * 0.64)
        let roofDepthY = -h * 0.16
        let sideDepthX = perspectiveSkew * w * 0.28

        // Tires (always horizontal & grounded)
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1).cgColor)
        let wheelW = w * 0.17
        let wheelH = h * 0.16
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.08 - wheelW, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.fillPath()

        // Receding inner side wall (shaded darker metallic gray for crisp 3D depth)
        if abs(sideDepthX) > 1.5 {
            let sidePath = UIBezierPath()
            if sideDepthX > 0 {
                // Vehicle is left of center -> show inner RIGHT side wall converging toward vanishing point
                let frontX = cargoRect.maxX - abs(sideDepthX) * 0.62
                sidePath.move(to: CGPoint(x: cargoRect.maxX, y: cargoRect.minY))
                sidePath.addLine(to: CGPoint(x: cargoRect.maxX, y: cargoRect.maxY))
                sidePath.addLine(to: CGPoint(x: frontX, y: cargoRect.maxY + roofDepthY * 0.72))
                sidePath.addLine(to: CGPoint(x: frontX, y: cargoRect.minY + roofDepthY))
            } else {
                // Vehicle is right of center -> show inner LEFT side wall converging toward vanishing point
                let frontX = cargoRect.minX + abs(sideDepthX) * 0.62
                sidePath.move(to: CGPoint(x: cargoRect.minX, y: cargoRect.minY))
                sidePath.addLine(to: CGPoint(x: cargoRect.minX, y: cargoRect.maxY))
                sidePath.addLine(to: CGPoint(x: frontX, y: cargoRect.maxY + roofDepthY * 0.72))
                sidePath.addLine(to: CGPoint(x: frontX, y: cargoRect.minY + roofDepthY))
            }
            sidePath.close()
            ctx.setFillColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1).cgColor)
            ctx.addPath(sidePath.cgPath)
            ctx.fillPath()
        }

        // True 1-point perspective foreshortened roof angled toward vanishing point
        let roofPath = UIBezierPath()
        let roofShift = sideDepthX * 0.45
        roofPath.move(to: CGPoint(x: cargoRect.minX + w * 0.05 + roofShift, y: cargoRect.minY + roofDepthY))
        roofPath.addLine(to: CGPoint(x: cargoRect.maxX - w * 0.05 + roofShift, y: cargoRect.minY + roofDepthY))
        roofPath.addLine(to: CGPoint(x: cargoRect.maxX, y: cargoRect.minY + 1))
        roofPath.addLine(to: CGPoint(x: cargoRect.minX, y: cargoRect.minY + 1))
        roofPath.close()
        ctx.setFillColor(UIColor(red: 236/255, green: 241/255, blue: 247/255, alpha: 1).cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()

        // Main upright cargo box rear face
        ctx.setFillColor(UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: cargoRect, cornerRadius: 3.5).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.75).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(UIBezierPath(roundedRect: cargoRect, cornerRadius: 3.5).cgPath)
        ctx.strokePath()

        // Center cargo door seam
        ctx.setStrokeColor(UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.72).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: rect.midX, y: cargoRect.minY + 3))
        ctx.addLine(to: CGPoint(x: rect.midX, y: cargoRect.maxY - 3))
        ctx.strokePath()

        // Amber reflective safety strip across rear cargo doors
        ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.94).cgColor)
        ctx.fill(CGRect(x: cargoRect.minX + 3, y: cargoRect.maxY - h * 0.09, width: cargoRect.width - 6, height: max(2.5, h * 0.05)))

        // Dark horizontal rear bumper + twin red taillights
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

    /// Upright 1-point perspective Passenger Bus / Coach (flat rear + receding inner side windows)
    private func draw3DBus(ctx: CGContext, rect: CGRect, perspectiveSkew: CGFloat) {
        ctx.saveGState()
        let w = rect.width
        let h = rect.height
        let bodyRect = CGRect(x: rect.minX + w * 0.04, y: rect.minY + h * 0.20, width: w * 0.92, height: h * 0.70)
        let roofDepthY = -h * 0.17
        let sideDepthX = perspectiveSkew * w * 0.28

        // Tires
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 1).cgColor)
        let wheelW = w * 0.16
        let wheelH = h * 0.14
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.08 - wheelW, y: rect.maxY - wheelH, width: wheelW, height: wheelH), cornerRadius: 2).cgPath)
        ctx.fillPath()

        // Receding inner side body + tinted window band
        if abs(sideDepthX) > 1.5 {
            let sidePath = UIBezierPath()
            if sideDepthX > 0 {
                let frontX = bodyRect.maxX - abs(sideDepthX) * 0.62
                sidePath.move(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY))
                sidePath.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY))
                sidePath.addLine(to: CGPoint(x: frontX, y: bodyRect.maxY + roofDepthY * 0.68))
                sidePath.addLine(to: CGPoint(x: frontX, y: bodyRect.minY + roofDepthY))
            } else {
                let frontX = bodyRect.minX + abs(sideDepthX) * 0.62
                sidePath.move(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY))
                sidePath.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY))
                sidePath.addLine(to: CGPoint(x: frontX, y: bodyRect.maxY + roofDepthY * 0.68))
                sidePath.addLine(to: CGPoint(x: frontX, y: bodyRect.minY + roofDepthY))
            }
            sidePath.close()
            ctx.setFillColor(UIColor(red: 168/255, green: 139/255, blue: 215/255, alpha: 1).cgColor)
            ctx.addPath(sidePath.cgPath)
            ctx.fillPath()

            let winPath = UIBezierPath()
            let winTopY = bodyRect.minY + h * 0.07
            let winBotY = bodyRect.minY + h * 0.34
            if sideDepthX > 0 {
                let frontX = bodyRect.maxX - abs(sideDepthX) * 0.54
                winPath.move(to: CGPoint(x: bodyRect.maxX - 1, y: winTopY))
                winPath.addLine(to: CGPoint(x: bodyRect.maxX - 1, y: winBotY))
                winPath.addLine(to: CGPoint(x: frontX, y: winBotY + roofDepthY * 0.72))
                winPath.addLine(to: CGPoint(x: frontX, y: winTopY + roofDepthY * 0.85))
            } else {
                let frontX = bodyRect.minX + abs(sideDepthX) * 0.54
                winPath.move(to: CGPoint(x: bodyRect.minX + 1, y: winTopY))
                winPath.addLine(to: CGPoint(x: bodyRect.minX + 1, y: winBotY))
                winPath.addLine(to: CGPoint(x: frontX, y: winBotY + roofDepthY * 0.72))
                winPath.addLine(to: CGPoint(x: frontX, y: winTopY + roofDepthY * 0.85))
            }
            winPath.close()
            ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.88).cgColor)
            ctx.addPath(winPath.cgPath)
            ctx.fillPath()
        }

        // True 1-point perspective roof + A/C pod
        let roofShift = sideDepthX * 0.45
        let roofPath = UIBezierPath()
        roofPath.move(to: CGPoint(x: bodyRect.minX + w * 0.06 + roofShift, y: bodyRect.minY + roofDepthY))
        roofPath.addLine(to: CGPoint(x: bodyRect.maxX - w * 0.06 + roofShift, y: bodyRect.minY + roofDepthY))
        roofPath.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY + 1))
        roofPath.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + 1))
        roofPath.close()
        ctx.setFillColor(UIColor(red: 233/255, green: 213/255, blue: 255/255, alpha: 1).cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()

        ctx.setFillColor(UIColor(red: 192/255, green: 132/255, blue: 252/255, alpha: 0.95).cgColor)
        let acRect = CGRect(x: rect.midX - w * 0.20 + roofShift * 0.5, y: bodyRect.minY + roofDepthY * 0.75, width: w * 0.40, height: h * 0.09)
        ctx.addPath(UIBezierPath(roundedRect: acRect, cornerRadius: 3).cgPath)
        ctx.fillPath()

        // Main upright bus rear body
        ctx.setFillColor(UIColor(red: 216/255, green: 180/255, blue: 254/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bodyRect, cornerRadius: 4.5).cgPath)
        ctx.fillPath()

        // Dark panoramic rear windshield
        let glassRect = CGRect(x: bodyRect.minX + w * 0.08, y: bodyRect.minY + h * 0.06, width: bodyRect.width - w * 0.16, height: bodyRect.height * 0.40)
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.92).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: glassRect, cornerRadius: 3).cgPath)
        ctx.fillPath()

        // Twin wide horizontal coach taillights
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
