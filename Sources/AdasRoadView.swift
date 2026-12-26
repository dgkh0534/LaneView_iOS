import UIKit
import CoreLocation
import QuartzCore

/// LaneView True 3D Highway & Urban ADAS Cockpit View for iPhone 16 Pro (Adaptive ProMotion 60Hz).
/// - True 1/Z pinhole 3D camera projection (world meters -> screen points) with OSM + AI road curvature
/// - Full Vietnam QCVN 41:2019 lane markings (double/dashed yellow centerline, dashed-to-solid white dividers,
///   cat's-eye reflective studs, raised 3D curbs, guardrails, shoulder gore chevrons)
/// - 3D ground-plane road surface markings (painted turn arrows per lane, zebra crosswalks, stop bars,
///   pedestrian warning diamonds, yellow speed-reduction bars, painted speed limit stencils)
/// - Minimalist 3D roadside urban buildings, trees & OSM side-road branches
/// - Studio 3D Clay Vehicles, Matrix LED headlights, HUD mirror OLED mode & viewport-aware framing
final class AdasRoadView: UIView {

    /// True 3D Pinhole Perspective Camera mapping metric world `(xM, heightM, zM)` -> 2D screen points.
    /// World origin: `xM = 0` at ego lane center, `heightM = 0` on road asphalt, `zM` = meters ahead of camera.
    private struct Adas3DCamera {
        let width: CGFloat
        let height: CGFloat
        let centerX: CGFloat
        let horizonY: CGFloat
        let roadSpanY: CGFloat
        let nearZ: CGFloat
        let farZ: CGFloat
        let camHeightM: CGFloat
        let laneWidthM: CGFloat
        let focalX: CGFloat
        let focalY: CGFloat
        let curvature: CGFloat
        let egoCenterSlot: CGFloat

        /// Screen Y of the road surface (`heightM = 0`) at forward distance `zM` meters.
        @inline(__always)
        func groundY(atZ zM: CGFloat) -> CGFloat {
            let z = max(nearZ * 0.45, zM)
            return horizonY + (camHeightM * focalY) / z
        }

        /// Pixels per real-world meter at forward distance `zM`.
        @inline(__always)
        func pxPerMeter(atZ zM: CGFloat) -> CGFloat {
            let z = max(nearZ * 0.45, zM)
            return focalX / z
        }

        /// Parabolic 3D road centerline lateral curve offset (in meters) at distance `zM`.
        @inline(__always)
        func curveOffsetM(atZ zM: CGFloat) -> CGFloat {
            let dz = max(0, zM - nearZ)
            return curvature * 0.0026 * pow(dz, 1.82)
        }

        /// Project any 3D world point `(xM, heightM, zM)` to screen coordinates.
        /// `xM` is meters right of ego lane center (`+right`, `-left`), `heightM` is meters above asphalt.
        @inline(__always)
        func project(xM: CGFloat, heightM: CGFloat = 0, zM: CGFloat) -> CGPoint {
            let z = max(nearZ * 0.45, zM)
            let ppm = focalX / z
            let sx = centerX + (xM + curveOffsetM(atZ: z)) * ppm
            let sy = horizonY + (camHeightM * focalY) / z - heightM * ppm
            return CGPoint(x: sx, y: sy)
        }

        /// Convert a lane boundary slot (`0` = left edge of forward carriageway, `laneCount` = right edge)
        /// into meters relative to ego lane center.
        @inline(__always)
        func laneSlotXMeters(_ slot: CGFloat) -> CGFloat {
            return (slot - egoCenterSlot) * laneWidthM
        }

        /// Inverse mapping: convert legacy normalized screen depth `t ∈ (0, 1]` (`y = horizonY + roadSpanY * t`) to meters `zM`.
        @inline(__always)
        func zMeters(forT t: CGFloat) -> CGFloat {
            let clampedT = max(nearZ / farZ, min(1.0, t))
            return nearZ / clampedT
        }

        /// Forward mapping: convert meters `zM` to normalized screen depth `t ∈ (0, 1]`.
        @inline(__always)
        func screenT(forZ zM: CGFloat) -> CGFloat {
            return max(0.0, min(1.0, nearZ / max(nearZ, zM)))
        }

        /// Distance-based atmospheric fade (`1.0` foreground -> `0.0` at `farZ`).
        @inline(__always)
        func distanceFade(atZ zM: CGFloat, fadeStartZ: CGFloat = 62.0) -> CGFloat {
            if zM <= fadeStartZ { return 1.0 }
            let span = max(10.0, farZ - fadeStartZ)
            return max(0.0, min(1.0, 1.0 - (zM - fadeStartZ) / span))
        }
    }

    private struct AdasSideBranch {
        let distM: CGFloat
        /// -1 = left side street, +1 = right side street
        let side: Int
        let widthM: CGFloat
    }

    /// Cached real-world OSM road topology ahead of the ego vehicle (recomputed only on GPS/heading/tile change).
    private struct AdasOsmRoadContext {
        var isOneWay: Bool = false
        var isMajor: Bool = true
        var isBridge: Bool = false
        var isTunnel: Bool = false
        var highwayType: String = "primary"
        var opposingLaneCount: Int = 1
        var osmCurvature: CGFloat = 0.0
        var turnLanes: [String] = []
        var upcomingCrosswalkDistM: CGFloat? = nil
        var hasTrafficSignalAhead: Bool = false
        var upcomingBranches: [AdasSideBranch] = []
    }

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var lastThermalCheck: CFTimeInterval = 0
    private var scrollPhase: CGFloat = 0
    private var worldScrollMeters: CGFloat = 0
    private var pulsePhase: CGFloat = 0
    private var telemetryDirty: Bool = true
    private var observer: NSObjectProtocol?

    private var cachedOsmContext = AdasOsmRoadContext()
    private var lastOsmCtxLat: Double = 0
    private var lastOsmCtxLon: Double = 0
    private var lastOsmCtxCourse: Double = -999
    private var lastOsmCtxRoadCount: Int = -1
    private var lastOsmCtxFeatureCount: Int = -1
    private var lastOsmCtxTime: CFTimeInterval = 0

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
            let speedMps = max(1.5, speedKmh / 3.6)
            worldScrollMeters = (worldScrollMeters + CGFloat(dt) * speedMps).truncatingRemainder(dividingBy: 7200.0)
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
        refreshOsmRoadContextIfNeeded(snap: snap, now: link.timestamp)
        let aiCurve = snap.aiCameraActive ? snap.roadCurvature : 0.0
        let osmCurve = cachedOsmContext.osmCurvature
        let targetCurve: CGFloat
        if snap.aiCameraActive && abs(aiCurve) > 0.04 {
            targetCurve = aiCurve * 0.70 + osmCurve * 0.30
        } else {
            targetCurve = osmCurve
        }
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
        let horizonY = topInset + visibleH * (isLandscape ? 0.16 : 0.21)
        let roadSpanY = max(120, h - horizonY)

        // Ensure OSM 3D context is populated even on initial static draw
        refreshOsmRoadContextIfNeeded(snap: snap, now: CACurrentMediaTime())
        let osmCtx = cachedOsmContext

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
                    UIColor(red: 196/255, green: 219/255, blue: 244/255, alpha: 1).cgColor,
                    UIColor(red: 227/255, green: 238/255, blue: 249/255, alpha: 1).cgColor,
                    UIColor(red: 242/255, green: 247/255, blue: 252/255, alpha: 1).cgColor
                  ])
        let skyLocs: [CGFloat] = isHudMirrorMode ? [0, 1] : [0, 0.65, 1]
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

        // 2. 3D Ground / Urban Map Plane Backdrop
        ctx.saveGState()
        let groundColors: [CGColor] = isHudMirrorMode
            ? [UIColor.black.cgColor, UIColor.black.cgColor]
            : (isDark
                ? [
                    UIColor(red: 15/255, green: 23/255, blue: 38/255, alpha: 1).cgColor,
                    UIColor(red: 11/255, green: 17/255, blue: 29/255, alpha: 1).cgColor,
                    UIColor(red: 8/255, green: 12/255, blue: 22/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 226/255, green: 233/255, blue: 241/255, alpha: 1).cgColor,
                    UIColor(red: 214/255, green: 223/255, blue: 232/255, alpha: 1).cgColor,
                    UIColor(red: 201/255, green: 212/255, blue: 223/255, alpha: 1).cgColor
                  ])
        let gLocs: [CGFloat] = isHudMirrorMode ? [0, 1] : [0, 0.45, 1]
        if let gGrad = CGGradient(colorsSpace: rgbColorSpace, colors: groundColors as CFArray, locations: gLocs) {
            ctx.drawLinearGradient(gGrad, start: CGPoint(x: w * 0.5, y: horizonY), end: CGPoint(x: w * 0.5, y: h), options: [])
        }
        ctx.restoreGState()

        // 3. True 3D Pinhole Perspective Camera (real world meters X, Y, Z -> 1/Z foreshortening!)
        let centerX = w * 0.5
        let isMotorbike = (snap.navVehicleMode == .motorbike)
        let defaultEgoLane = isMotorbike ? (laneCount - 1) : (laneCount == 2 ? 0 : (laneCount / 2))
        let egoLaneIndex: Int
        if let snapped = snap.snappedLaneIndex, snapped >= 0 && snapped < laneCount && !isMotorbike {
            egoLaneIndex = snapped
        } else {
            egoLaneIndex = defaultEgoLane
        }
        let egoCenterSlot = CGFloat(egoLaneIndex) + 0.5
        let effectiveRoadW = isLandscape ? min(w * 0.72, h * 1.48) : w
        let laneWidthM: CGFloat = 3.60
        let nearZ: CGFloat = 4.60
        let farZ: CGFloat = 155.0
        let camHeightM: CGFloat = isLandscape ? 3.85 : 4.25
        let botLaneW = (effectiveRoadW * 1.56) / 3.0
        let focalX = (botLaneW * nearZ) / laneWidthM
        let focalY = (roadSpanY * nearZ) / camHeightM

        let cam = Adas3DCamera(
            width: w,
            height: h,
            centerX: centerX,
            horizonY: horizonY,
            roadSpanY: roadSpanY,
            nearZ: nearZ,
            farZ: farZ,
            camHeightM: camHeightM,
            laneWidthM: laneWidthM,
            focalX: focalX,
            focalY: focalY,
            curvature: displayCurvature,
            egoCenterSlot: egoCenterSlot
        )

        // Two-way opposing carriageway + shoulder widths in real meters
        let isExpressway = osmCtx.isBridge || osmCtx.highwayType == "motorway" || osmCtx.highwayType == "trunk" || snap.speedLimitKmh >= 80
        let opposingLanes = osmCtx.isOneWay ? 0 : max(1, min(2, osmCtx.opposingLaneCount))
        let medianGapM: CGFloat = (!osmCtx.isOneWay && (isExpressway || laneCount >= 3)) ? 0.56 : (!osmCtx.isOneWay ? 0.30 : 0.0)
        let leftShoulderM: CGFloat = osmCtx.isOneWay ? (isExpressway ? 1.15 : 0.75) : 0.75
        let rightShoulderM: CGFloat = isExpressway ? 1.55 : 0.90

        let forwardLeftXM = cam.laneSlotXMeters(0)
        let forwardRightXM = cam.laneSlotXMeters(CGFloat(laneCount))
        let roadLeftEdgeXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * laneWidthM - leftShoulderM
        let roadRightEdgeXM = forwardRightXM + rightShoulderM
        let leftOuterEdgeSlot = (roadLeftEdgeXM / laneWidthM) + egoCenterSlot
        let rightOuterEdgeSlot = (roadRightEdgeXM / laneWidthM) + egoCenterSlot

        func singleLaneWidth(at t: CGFloat) -> CGFloat {
            let z = cam.zMeters(forT: t)
            return cam.pxPerMeter(atZ: z) * laneWidthM
        }
        func laneX(index: CGFloat, at t: CGFloat) -> CGFloat {
            let z = cam.zMeters(forT: t)
            return cam.project(xM: cam.laneSlotXMeters(index), zM: z).x
        }
        func laneCenterX(lane: Int, at t: CGFloat) -> CGFloat {
            return laneX(index: CGFloat(lane) + 0.5, at: t)
        }

        // Precompute road-name shoulder side so 3D props / streetlights never collide with the street name
        let rawRoadName = snap.currentRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        let roadNameRightShoulder = (w - laneX(index: rightOuterEdgeSlot, at: 0.50)) >= laneX(index: leftOuterEdgeSlot, at: 0.50)
        let avoidLightSide: Int? = rawRoadName.isEmpty ? nil : (roadNameRightShoulder ? 1 : -1)

        // Compute effective upcoming crosswalk / stop-line distance (OSM feature OR live AI traffic light OR imminent turn)
        let effectiveCrosswalkZ: CGFloat?
        if let osmCwZ = osmCtx.upcomingCrosswalkDistM, osmCwZ >= 7.0 && osmCwZ <= 115.0 {
            effectiveCrosswalkZ = osmCwZ
        } else if snap.aiCameraActive && snap.aiTrafficLightState != nil {
            effectiveCrosswalkZ = 38.0
        } else if snap.navTurnDirection != 0, let td = snap.navTurnDistanceMeters, td >= 12 && td <= 85 {
            effectiveCrosswalkZ = CGFloat(td)
        } else {
            effectiveCrosswalkZ = nil
        }

        // Effective branching side roads (real OSM branches + active turn branch fallback)
        var activeBranches = osmCtx.upcomingBranches
        if activeBranches.isEmpty, snap.navTurnDirection != 0, let td = snap.navTurnDistanceMeters, td >= 14 && td <= 110 {
            activeBranches.append(AdasSideBranch(distM: CGFloat(td), side: snap.navTurnDirection < 0 ? -1 : 1, widthM: 8.5))
        }

        // 3A. Distant Skyline Ridge (drawn BEFORE foreground 3D buildings & horizon mist)
        if !isHudMirrorMode {
            drawSkylineRidge(ctx: ctx, width: w, horizonY: horizonY, isLandscape: isLandscape, isNightGlow: isNightGlow)
        }

        // 3B. True 3D World Ground Grid, Sidewalks, Grass Verges, Raised Curbs & Branching Side Roads
        draw3DTerrainAndSideRoads(
            ctx: ctx,
            cam: cam,
            roadLeftXM: roadLeftEdgeXM,
            roadRightXM: roadRightEdgeXM,
            branches: activeBranches,
            isDark: isDark,
            isNightGlow: isNightGlow,
            isExpressway: isExpressway
        )

        // 3C. True 3D Asphalt Deck, Subtle Tire-Track Lane Wear & Emergency Shoulder Shading
        draw3DAsphaltDeck(
            ctx: ctx,
            cam: cam,
            roadLeftXM: roadLeftEdgeXM,
            roadRightXM: roadRightEdgeXM,
            forwardLeftXM: forwardLeftXM,
            forwardRightXM: forwardRightXM,
            laneCount: laneCount,
            opposingLanes: opposingLanes,
            medianGapM: medianGapM,
            isDark: isDark,
            isExpressway: isExpressway
        )

        // 4. Glowing Recommended Ego Lane Carpet (true 3D ground-projected ribbon + crisp edge rails)
        let glowBase = isDanger
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : (isMotorbike
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                : UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1))
        draw3DEgoLaneCarpet(
            ctx: ctx,
            cam: cam,
            egoLaneIndex: egoLaneIndex,
            glowBase: glowBase,
            isDark: isDark
        )

        // 5. Detailed Vietnam QCVN 41:2019 3D Lane Markings:
        //    - Centerline (Double Solid Yellow / Dashed Yellow / 3D Concrete Jersey Median)
        //    - Same-direction Dashed White -> Solid Approach White before intersections
        //    - Solid Yellow/White Edge Lines + Shoulder Gore Chevrons + 3D Cat's-Eye Reflective Studs
        //    - Lane Departure Warning (LDW) Glowing Rail
        let beamMinT: CGFloat = displayHighBeamAlpha > 0.15 ? 0.08 : (displayLowBeamAlpha > 0.15 ? 0.40 : 1.1)
        let beamBoost: CGFloat = displayHighBeamAlpha > 0.15 ? (0.20 * displayHighBeamAlpha) : (0.14 * displayLowBeamAlpha)
        let beamMaxZ: CGFloat = displayHighBeamAlpha > 0.15 ? 85.0 : (displayLowBeamAlpha > 0.15 ? 36.0 : 0.0)

        draw3DDetailedLaneMarkings(
            ctx: ctx,
            cam: cam,
            laneCount: laneCount,
            opposingLanes: opposingLanes,
            egoLaneIndex: egoLaneIndex,
            forwardLeftXM: forwardLeftXM,
            forwardRightXM: forwardRightXM,
            roadLeftXM: roadLeftEdgeXM,
            roadRightXM: roadRightEdgeXM,
            medianGapM: medianGapM,
            isOneWay: osmCtx.isOneWay,
            isExpressway: isExpressway,
            isDark: isDark,
            isNightGlow: isNightGlow,
            beamMaxZ: beamMaxZ,
            beamBoost: beamBoost,
            crosswalkZ: effectiveCrosswalkZ,
            branches: activeBranches,
            ldwDirection: snap.aiCameraActive ? snap.ldwDirection : 0
        )

        // 5B. Detailed 3D Road Surface Directional Markings (Painted Lane Turn Arrows, Speed Stencils,
        //     Zebra Crosswalk, Solid Stop Bar, Pedestrian Diamonds & Yellow Speed-Reduction Bars)
        let resolvedTurnLanes = resolveTurnLanesForDisplay(
            laneCount: laneCount,
            osmTurnLanes: !snap.osmTurnLanes.isEmpty ? snap.osmTurnLanes : osmCtx.turnLanes,
            navTurnDirection: snap.navTurnDirection,
            navTurnDistM: snap.navTurnDistanceMeters
        )
        draw3DRoadSurfaceGuidance(
            ctx: ctx,
            cam: cam,
            laneCount: laneCount,
            opposingLanes: opposingLanes,
            egoLaneIndex: egoLaneIndex,
            forwardLeftXM: forwardLeftXM,
            forwardRightXM: forwardRightXM,
            medianGapM: medianGapM,
            turnLanes: resolvedTurnLanes,
            speedLimitKmh: snap.speedLimitKmh,
            crosswalkZ: effectiveCrosswalkZ,
            isRedLightOrStop: (snap.aiTrafficLightState == "Đỏ" || osmCtx.hasTrafficSignalAhead),
            navTurnDirection: snap.navTurnDirection,
            navTurnDistM: snap.navTurnDistanceMeters,
            isDark: isDark,
            isNightGlow: isNightGlow
        )

        // 5C. Animated Forward Cruise / Radar Energy Chevrons along Ego Lane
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

        // 5D. 3D Navigation Target Lane Highlight + Curved 3D Turn Path (when approaching turn <= 250m)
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

        // 6A. Subtle Perspective Speed Streaks on Outer Asphalt Shoulders (when moving >= 20 km/h)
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

        // 6B. True 3D Raised Roadside Curbs, Highway W-Beam Guardrails, Minimalist 3D City Buildings & Trees
        if !isHudMirrorMode {
            draw3DRoadsideArchitecture(
                ctx: ctx,
                cam: cam,
                roadLeftXM: roadLeftEdgeXM,
                roadRightXM: roadRightEdgeXM,
                branches: activeBranches,
                isDark: isDark,
                isNightGlow: isNightGlow,
                isExpressway: isExpressway,
                avoidSide: avoidLightSide
            )
        }

        // 6C. Scrolling 3D Perspective Roadside Reflective Guide Posts / Bollards (both outer shoulders)
        ctx.saveGState()
        let bollardCount = 8
        for sideSlot in [leftOuterEdgeSlot - 0.10, rightOuterEdgeSlot + 0.10] {
            let isRightSide = sideSlot > 0
            for i in 0..<bollardCount {
                let raw = (CGFloat(i) + scrollPhase) / CGFloat(bollardCount)
                let t = raw * raw
                if t <= 0.05 || t >= 0.99 { continue }
                let bz = cam.zMeters(forT: t)
                let inBranchGap = activeBranches.contains { br in
                    ((br.side > 0) == isRightSide) && abs(bz - br.distM) < (br.widthM * 0.65)
                }
                if inBranchGap { continue }
                let bx = laneX(index: sideSlot, at: t)
                let by = horizonY + (h - horizonY) * t
                guard bx > -8 && bx < w + 8 else { continue }
                let postH = 3.5 + t * 19.0
                let postW = max(1.5, 1.3 + t * 3.4)
                let alpha = min(0.85, 0.16 + t * 0.68) * cam.distanceFade(atZ: bz, fadeStartZ: 68.0)
                if alpha < 0.04 { continue }
                let isLitByBeams = (t >= beamMinT && t <= 0.78)
                ctx.setFillColor((isNightGlow ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: alpha) : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: alpha)).cgColor)
                ctx.fill(CGRect(x: bx - postW * 0.5, y: by - postH, width: postW, height: postH))
                let refAlpha = min(1.0, alpha + 0.12 + (isLitByBeams ? 0.24 : 0.0))
                let refColor = !isRightSide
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

        // 6D. Scrolling Highway Streetlights with warm amber asphalt light pools (Night/Dark mode)
        if isNightGlow && !isHudMirrorMode {
            drawHighwayStreetlights(
                ctx: ctx,
                canvasWidth: w,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                laneCount: laneCount,
                leftEdgeSlot: leftOuterEdgeSlot,
                rightEdgeSlot: rightOuterEdgeSlot,
                avoidSide: avoidLightSide,
                laneX: laneX
            )
        }

        // 7. Smooth Atmospheric Horizon Mist (dissolves distant road & buildings seamlessly into sky)
        ctx.saveGState()
        let mistColor = isHudMirrorMode
            ? UIColor.black
            : (isDark
                ? UIColor(red: 16/255, green: 28/255, blue: 48/255, alpha: 1)
                : UIColor(red: 237/255, green: 244/255, blue: 251/255, alpha: 1))
        let mistColors: [CGColor] = [
            mistColor.withAlphaComponent(0.98).cgColor,
            mistColor.withAlphaComponent(0.55).cgColor,
            mistColor.withAlphaComponent(0.0).cgColor
        ]
        if let mGrad = CGGradient(colorsSpace: rgbColorSpace, colors: mistColors as CFArray, locations: [0, 0.35, 1]) {
            ctx.drawLinearGradient(mGrad, start: CGPoint(x: centerX, y: horizonY - 3), end: CGPoint(x: centerX, y: horizonY + h * 0.11), options: [])
        }
        ctx.restoreGState()

        // 7A. 3D Perspective Roadside Street Name (hugs outer curb, clear of streetlight poles)
        if !rawRoadName.isEmpty {
            let displayRoad = rawRoadName.count > 28 ? String(rawRoadName.prefix(27)) + "…" : rawRoadName
            let useRightShoulder = roadNameRightShoulder

            // Hug cleanly right beside the outer curb line so text never hits outer streetlights
            let shoulderSlot: CGFloat = useRightShoulder ? (rightOuterEdgeSlot + 0.14) : (leftOuterEdgeSlot - 0.14)

            let pBottom = CGPoint(x: laneX(index: shoulderSlot, at: 1.0), y: h)
            let pTop = CGPoint(x: laneX(index: shoulderSlot, at: 0.04), y: horizonY + roadSpanY * 0.04)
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
        let egoAspect: CGFloat = egoCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.19
        let egoW = min(egoLaneW * 0.50, isLandscape ? 70 : 88)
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
            let leadAspect: CGFloat = leadCarImage.map { $0.size.height / max(1, $0.size.width) } ?? 1.19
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

                let baseCarW = max(18, min(laneW * 0.45, isLandscape ? 54 : 66))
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
                switch car.vehicleType {
                case .car:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.36)
                    draw3DUnifiedSedan(ctx: ctx, rect: localRect, perspectiveSkew: perspectiveSkew, isEgo: false)
                case .motorbike, .bicycle:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.32)
                    draw3DMotorbike(ctx: ctx, rect: localRect, isBicycle: car.vehicleType == .bicycle)
                case .truck:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.40)
                    draw3DTruck(ctx: ctx, rect: localRect, perspectiveSkew: perspectiveSkew)
                case .bus:
                    drawVehicleShadow(ctx: ctx, rect: localRect, alpha: 0.40)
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
        let shadowCols: [CGColor] = [
            UIColor.black.withAlphaComponent(0.46).cgColor,
            UIColor.black.withAlphaComponent(0.18).cgColor,
            UIColor.black.withAlphaComponent(0.0).cgColor
        ]
        if let sg = CGGradient(colorsSpace: rgbColorSpace, colors: shadowCols as CFArray, locations: [0, 0.55, 1]) {
            ctx.translateBy(x: egoRect.midX, y: egoRect.maxY - egoH * 0.07)
            ctx.scaleBy(x: max(0.05, (egoW * 0.48) / 100.0), y: max(0.05, (egoH * 0.14) / 100.0))
            ctx.drawRadialGradient(sg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 100, options: [])
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: egoRect.midX, y: egoRect.midY)
        let localEgoRect: CGRect
        switch egoStyle {
        case .sedan:
            localEgoRect = CGRect(x: -egoW * 0.5, y: -egoH * 0.5, width: egoW, height: egoH)
            draw3DUnifiedSedan(ctx: ctx, rect: localEgoRect, perspectiveSkew: 0, isEgo: true)
        case .suv:
            let suvW = egoW * 1.05
            let suvH = egoH * 1.03
            localEgoRect = CGRect(x: -suvW * 0.5, y: -suvH * 0.5, width: suvW, height: suvH)
            draw3DEgoSUV(ctx: ctx, rect: localEgoRect)
        case .pickup:
            let pkW = egoW * 1.06
            let pkH = egoH * 1.10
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
            let gantryT: CGFloat = 0.14
            let gantryLeftX = max(22, laneX(index: leftOuterEdgeSlot, at: gantryT) - 14)
            let gantryRightX = min(w - 22, laneX(index: rightOuterEdgeSlot, at: gantryT) + 14)
            let gantryGroundY = horizonY + roadSpanY * gantryT
            let gantryY = max(topInset + 38, gantryGroundY - 46)
            draw3DOverheadGantry(
                ctx: ctx,
                leftX: gantryLeftX,
                rightX: gantryRightX,
                beamY: gantryY,
                groundY: gantryGroundY,
                boards: snap.detectedGantryBoards,
                isLandscape: isLandscape
            )
        } else if snap.aiCameraActive, let tlState = snap.aiTrafficLightState {
            let gantryX = laneX(index: CGFloat(laneCount) * 0.5, at: 0.12)
            let gantryY = max(topInset + 56, horizonY - 10)
            draw3DTrafficLightGantry(ctx: ctx, center: CGPoint(x: gantryX, y: gantryY), state: tlState, isLandscape: isLandscape)
        }

        // 10C. FIXED Non-Moving 3D Roadside Vietnamese QCVN 41:2019 Signposts (left & right shoulders)
        if !renderSigns.isEmpty {
            let fixedSignT: CGFloat = 0.27
            let fixedSize: CGFloat = isLandscape ? 32 : 38
            let leftSigns = renderSigns.values.filter { $0.side < 0 && $0.alpha > 0.02 }.sorted { $0.id < $1.id }
            let rightSigns = renderSigns.values.filter { $0.side >= 0 && $0.alpha > 0.02 }.sorted { $0.id < $1.id }

            for (sideIdx, group) in [leftSigns, rightSigns].enumerated() where !group.isEmpty {
                let shoulderSlot: CGFloat = sideIdx == 0 ? (leftOuterEdgeSlot - 0.18) : (rightOuterEdgeSlot + 0.18)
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

        // Pulsing emerald-cyan curved 3D target lane ribbon
        let ribbonSteps = 14
        let path = UIBezierPath()
        path.move(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.06, 0.06), y: horizonY + roadSpanY * 0.06))
        for s in 0...ribbonSteps {
            let t = 0.06 + 0.80 * (CGFloat(s) / CGFloat(ribbonSteps))
            path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane + 1) - 0.06, t), y: horizonY + roadSpanY * t))
        }
        for s in stride(from: ribbonSteps, through: 0, by: -1) {
            let t = 0.06 + 0.80 * (CGFloat(s) / CGFloat(ribbonSteps))
            path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.06, t), y: horizonY + roadSpanY * t))
        }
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

    /// Studio-rendered 3D sculpted Tesla/GOFA clay sedan (`universal_ego_3d` / `lead_sedan_3d`)
    /// with 1-point perspective horizontal shear on side lanes (hood converges toward vanishing point
    /// while rear bumper stays 100% level & upright — zero boxy cartoon rectangles!).
    private func draw3DUnifiedSedan(ctx: CGContext, rect: CGRect, perspectiveSkew: CGFloat, isEgo: Bool) {
        let img = isEgo ? egoCarImage : (leadCarImage ?? egoCarImage)
        if let studioImg = img {
            ctx.saveGState()
            // Pure horizontal perspective shear anchored at rear axle (`y = rect.maxY - h * 0.16`)
            // so rear tires & rear bumper stay 100% horizontal while hood points naturally toward horizon!
            if !isEgo && abs(perspectiveSkew) > 0.04 {
                let anchorY = rect.maxY - rect.height * 0.16
                let shearC = -perspectiveSkew * 0.13
                ctx.translateBy(x: 0, y: anchorY)
                ctx.concatenate(CGAffineTransform(a: 1.0, b: 0.0, c: shearC, d: 1.0, tx: 0.0, ty: 0.0))
                ctx.translateBy(x: 0, y: -anchorY)
            }
            studioImg.draw(in: rect)

            // Crisp recessed ruby LED tail accents integrated smoothly into the sculpted 3D clay bumper
            let w = rect.width
            let h = rect.height
            let lampY = rect.minY + h * 0.715
            let lampW = w * 0.18
            let lampH = max(2.2, h * 0.032)
            let rubyAlpha: CGFloat = isEgo ? 0.55 : 0.42
            ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: rubyAlpha).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.11, y: lampY, width: lampW, height: lampH), cornerRadius: lampH * 0.5).cgPath)
            ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.11 - lampW, y: lampY, width: lampW, height: lampH), cornerRadius: lampH * 0.5).cgPath)
            ctx.fillPath()
            ctx.restoreGState()
            return
        }

        // Sculpted gradient fallback if asset bundle ever absent
        let w = rect.width, h = rect.height
        ctx.saveGState()
        let hull = UIBezierPath(roundedRect: rect.insetBy(dx: w * 0.07, dy: h * 0.04), cornerRadius: w * 0.24)
        ctx.addPath(hull.cgPath)
        ctx.clip()
        let cols: [CGColor] = [
            UIColor.white.cgColor,
            UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1).cgColor,
            UIColor(red: 186/255, green: 198/255, blue: 214/255, alpha: 1).cgColor
        ]
        if let g = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
    }

    /// Studio sculpted pearl-white 3D SUV Ego model (aerodynamic tapered cabin + metallic clay gradient)
    private func draw3DEgoSUV(ctx: CGContext, rect: CGRect) {
        let w = rect.width, h = rect.height
        ctx.saveGState()
        // Grounded wide tires
        ctx.setFillColor(UIColor(red: 22/255, green: 30/255, blue: 46/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.05, y: rect.maxY - h * 0.24, width: w * 0.16, height: h * 0.20), cornerRadius: 3.5).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.21, y: rect.maxY - h * 0.24, width: w * 0.16, height: h * 0.20), cornerRadius: 3.5).cgPath)
        ctx.fillPath()

        // Aerodynamic tapered 3D SUV body shell with pearl clay gradient
        let hull = UIBezierPath()
        hull.move(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.04))
        hull.addQuadCurve(to: CGPoint(x: rect.maxX - w * 0.20, y: rect.minY + h * 0.04), controlPoint: CGPoint(x: rect.midX, y: rect.minY))
        hull.addQuadCurve(to: CGPoint(x: rect.maxX - w * 0.06, y: rect.minY + h * 0.34), controlPoint: CGPoint(x: rect.maxX - w * 0.08, y: rect.minY + h * 0.10))
        hull.addLine(to: CGPoint(x: rect.maxX - w * 0.05, y: rect.maxY - h * 0.12))
        hull.addQuadCurve(to: CGPoint(x: rect.maxX - w * 0.16, y: rect.maxY - h * 0.04), controlPoint: CGPoint(x: rect.maxX - w * 0.05, y: rect.maxY - h * 0.04))
        hull.addLine(to: CGPoint(x: rect.minX + w * 0.16, y: rect.maxY - h * 0.04))
        hull.addQuadCurve(to: CGPoint(x: rect.minX + w * 0.05, y: rect.maxY - h * 0.12), controlPoint: CGPoint(x: rect.minX + w * 0.05, y: rect.maxY - h * 0.04))
        hull.addLine(to: CGPoint(x: rect.minX + w * 0.06, y: rect.minY + h * 0.34))
        hull.addQuadCurve(to: CGPoint(x: rect.minX + w * 0.20, y: rect.minY + h * 0.04), controlPoint: CGPoint(x: rect.minX + w * 0.08, y: rect.minY + h * 0.10))
        hull.close()

        ctx.saveGState()
        ctx.addPath(hull.cgPath)
        ctx.clip()
        let bodyCols: [CGColor] = [
            UIColor.white.cgColor,
            UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1).cgColor,
            UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 1).cgColor
        ]
        if let g = CGGradient(colorsSpace: rgbColorSpace, colors: bodyCols as CFArray, locations: [0, 0.58, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.55).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(hull.cgPath)
        ctx.strokePath()

        // Side mirrors
        ctx.setFillColor(UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX, y: rect.minY + h * 0.25, width: w * 0.09, height: h * 0.06), cornerRadius: 2.5).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.09, y: rect.minY + h * 0.25, width: w * 0.09, height: h * 0.06), cornerRadius: 2.5).cgPath)
        ctx.fillPath()

        // Smoked panoramic glass + elevated pearl roof + aluminum rails
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.88).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.15, y: rect.minY + h * 0.22, width: w * 0.70, height: h * 0.44), cornerRadius: w * 0.12).cgPath)
        ctx.fillPath()

        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.18, y: rect.minY + h * 0.24, width: w * 0.64, height: h * 0.30), cornerRadius: w * 0.09).cgPath)
        ctx.fillPath()

        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.85).cgColor)
        ctx.setLineWidth(1.8)
        ctx.move(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.26))
        ctx.addLine(to: CGPoint(x: rect.minX + w * 0.22, y: rect.minY + h * 0.52))
        ctx.move(to: CGPoint(x: rect.maxX - w * 0.22, y: rect.minY + h * 0.26))
        ctx.addLine(to: CGPoint(x: rect.maxX - w * 0.22, y: rect.minY + h * 0.52))
        ctx.strokePath()

        // Continuous full-width ruby LED taillight strip
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.90).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.12, y: rect.minY + h * 0.74, width: w * 0.76, height: max(3.2, h * 0.042)), cornerRadius: 2).cgPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Studio sculpted pearl-titanium 3D Pickup Ego model (Ford Ranger Wildtrak clay aesthetic)
    private func draw3DEgoPickup(ctx: CGContext, rect: CGRect) {
        let w = rect.width, h = rect.height
        ctx.saveGState()
        ctx.setFillColor(UIColor(red: 22/255, green: 30/255, blue: 46/255, alpha: 1).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.03, y: rect.maxY - h * 0.24, width: w * 0.17, height: h * 0.20), cornerRadius: 3.5).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.20, y: rect.maxY - h * 0.24, width: w * 0.17, height: h * 0.20), cornerRadius: 3.5).cgPath)
        ctx.fillPath()

        let bodyPath = UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.06, y: rect.minY + h * 0.04, width: w * 0.88, height: h * 0.88), cornerRadius: w * 0.17)
        ctx.saveGState()
        ctx.addPath(bodyPath.cgPath)
        ctx.clip()
        let cols: [CGColor] = [
            UIColor.white.cgColor,
            UIColor(red: 232/255, green: 238/255, blue: 245/255, alpha: 1).cgColor,
            UIColor(red: 192/255, green: 204/255, blue: 218/255, alpha: 1).cgColor
        ]
        if let g = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.6).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(bodyPath.cgPath)
        ctx.strokePath()

        // Double-cab roof + smoked rear cab window
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.14, y: rect.minY + h * 0.15, width: w * 0.72, height: h * 0.25), cornerRadius: 7).cgPath)
        ctx.fillPath()
        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.90).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.16, y: rect.minY + h * 0.38, width: w * 0.68, height: h * 0.07), cornerRadius: 2.5).cgPath)
        ctx.fillPath()

        // Tonneau bed liner + metallic sport roll-bar
        let bed = CGRect(x: rect.minX + w * 0.14, y: rect.minY + h * 0.47, width: w * 0.72, height: h * 0.32)
        ctx.setFillColor(UIColor(red: 38/255, green: 49/255, blue: 66/255, alpha: 0.94).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: bed, cornerRadius: 4).cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(UIColor(red: 186/255, green: 198/255, blue: 214/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(2.2)
        ctx.move(to: CGPoint(x: bed.minX + 3, y: bed.minY + 4))
        ctx.addLine(to: CGPoint(x: bed.maxX - 3, y: bed.minY + 4))
        ctx.strokePath()

        // Signature C-clamp vertical ruby taillights
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.94).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.minX + w * 0.08, y: rect.minY + h * 0.66, width: w * 0.09, height: h * 0.15), cornerRadius: 2).cgPath)
        ctx.addPath(UIBezierPath(roundedRect: CGRect(x: rect.maxX - w * 0.17, y: rect.minY + h * 0.66, width: w * 0.09, height: h * 0.15), cornerRadius: 2).cgPath)
        ctx.fillPath()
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
        leftEdgeSlot: CGFloat = 0,
        rightEdgeSlot: CGFloat? = nil,
        avoidSide: Int?,
        laneX: (CGFloat, CGFloat) -> CGFloat
    ) {
        let resolvedRightEdge = rightEdgeSlot ?? CGFloat(laneCount)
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
                let sideSlot: CGFloat = isRight ? (resolvedRightEdge + 0.34) : (leftEdgeSlot - 0.34)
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
        // Strictly off during daytime — ZERO floating blue dots above the car roof!
        guard lowBeamAlpha > 0.02 || highBeamAlpha > 0.02 else { return }

        let drlY = egoY - egoH * 0.30
        ctx.saveGState()
        ctx.setBlendMode(.screen)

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

        // Main upright cargo box rear face (smooth 3D metallic clay gradient matching studio sedan!)
        let cargoPath = UIBezierPath(roundedRect: cargoRect, cornerRadius: 5.5)
        ctx.saveGState()
        ctx.addPath(cargoPath.cgPath)
        ctx.clip()
        let truckCols: [CGColor] = [
            UIColor(red: 236/255, green: 242/255, blue: 249/255, alpha: 1).cgColor,
            UIColor(red: 206/255, green: 217/255, blue: 230/255, alpha: 1).cgColor,
            UIColor(red: 175/255, green: 190/255, blue: 208/255, alpha: 1).cgColor
        ]
        if let tg = CGGradient(colorsSpace: rgbColorSpace, colors: truckCols as CFArray, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(tg, start: CGPoint(x: cargoRect.midX, y: cargoRect.minY), end: CGPoint(x: cargoRect.midX, y: cargoRect.maxY), options: [])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.72).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(cargoPath.cgPath)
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

        // Main upright bus rear body (smooth cool silver-lavender 3D clay gradient matching studio sedan!)
        let busPath = UIBezierPath(roundedRect: bodyRect, cornerRadius: 6.5)
        ctx.saveGState()
        ctx.addPath(busPath.cgPath)
        ctx.clip()
        let busCols: [CGColor] = [
            UIColor(red: 238/255, green: 232/255, blue: 252/255, alpha: 1).cgColor,
            UIColor(red: 210/255, green: 202/255, blue: 238/255, alpha: 1).cgColor,
            UIColor(red: 182/255, green: 174/255, blue: 218/255, alpha: 1).cgColor
        ]
        if let bg = CGGradient(colorsSpace: rgbColorSpace, colors: busCols as CFArray, locations: [0, 0.55, 1]) {
            ctx.drawLinearGradient(bg, start: CGPoint(x: bodyRect.midX, y: bodyRect.minY), end: CGPoint(x: bodyRect.midX, y: bodyRect.maxY), options: [])
        }
        ctx.restoreGState()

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

    // MARK: - Live OSM 3D Road Context Extractor (Curvature, Two-Way, Crosswalks & Branches)
    private func refreshOsmRoadContextIfNeeded(snap: TelemetrySnapshot, now: CFTimeInterval) {
        let loc = snap.currentLocation
        let lat = loc?.coordinate.latitude ?? 0
        let lon = loc?.coordinate.longitude ?? 0
        let course = snap.courseDeg
        let roadCount = snap.osmRoadGeometries.count
        let featCount = snap.osmSuperMapFeatures.count

        let movedDeg = hypot(lat - lastOsmCtxLat, lon - lastOsmCtxLon)
        let courseDelta = abs(course - lastOsmCtxCourse)
        let unchanged = (roadCount == lastOsmCtxRoadCount)
            && (featCount == lastOsmCtxFeatureCount)
            && (movedDeg < 0.000028)
            && (courseDelta < 4.0)
            && ((now - lastOsmCtxTime) < 0.65)
        if unchanged { return }

        lastOsmCtxLat = lat
        lastOsmCtxLon = lon
        lastOsmCtxCourse = course
        lastOsmCtxRoadCount = roadCount
        lastOsmCtxFeatureCount = featCount
        lastOsmCtxTime = now

        var ctxOut = AdasOsmRoadContext()
        guard let userCoord = loc?.coordinate, !snap.osmRoadGeometries.isEmpty else {
            ctxOut.turnLanes = snap.osmTurnLanes
            ctxOut.isOneWay = (snap.speedLimitKmh >= 80)
            ctxOut.isMajor = (snap.speedLimitKmh >= 60)
            ctxOut.opposingLaneCount = ctxOut.isOneWay ? 0 : 1
            cachedOsmContext = ctxOut
            return
        }

        let cosLat = max(0.2, cos(userCoord.latitude * .pi / 180.0))
        func bearingDeg(from a: OsmCoord, to b: OsmCoord) -> Double {
            let dx = (b.longitude - a.longitude) * 111320.0 * cosLat
            let dy = (b.latitude - a.latitude) * 111320.0
            let deg = atan2(dx, dy) * 180.0 / .pi
            return deg >= 0 ? deg : deg + 360.0
        }
        func signedAngleDelta(from a: Double, to b: Double) -> Double {
            var d = (b - a).truncatingRemainder(dividingBy: 360.0)
            if d > 180.0 { d -= 360.0 }
            if d < -180.0 { d += 360.0 }
            return d
        }

        // 1. Match active road segment closest to vehicle (preferring heading alignment when moving)
        let hasCourse = (course >= 0 && (snap.speedKmh ?? 0) >= 3)
        var bestRoad: OsmRoadGeometry? = nil
        var bestSegIdx: Int = 0
        var bestSegT: Double = 0
        var bestReversed: Bool = false
        var bestScore: Double = Double.greatestFiniteMagnitude

        for road in snap.osmRoadGeometries where road.coordinates.count >= 2 && !road.isTunnel {
            for i in 0..<(road.coordinates.count - 1) {
                let a = road.coordinates[i]
                let b = road.coordinates[i + 1]
                let ax = (a.longitude - userCoord.longitude) * 111320.0 * cosLat
                let ay = (a.latitude - userCoord.latitude) * 111320.0
                let bx = (b.longitude - userCoord.longitude) * 111320.0 * cosLat
                let by = (b.latitude - userCoord.latitude) * 111320.0
                let dx = bx - ax
                let dy = by - ay
                let len2 = dx * dx + dy * dy
                if len2 < 0.25 { continue }
                let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                let d = hypot(ax + t * dx, ay + t * dy)
                if d > 42.0 { continue }

                let segB = bearingDeg(from: a, to: b)
                let diffFwd = abs(signedAngleDelta(from: course, to: segB))
                let diffRev = abs(signedAngleDelta(from: course, to: (segB + 180.0).truncatingRemainder(dividingBy: 360.0)))
                let useRev = (!road.isOneWay && hasCourse && diffRev < diffFwd)
                let minHeadingDiff = hasCourse ? (useRev ? diffRev : diffFwd) : 0.0
                let score = d + minHeadingDiff * 0.22 - (road.isMajor ? 3.5 : 0.0)
                if score < bestScore {
                    bestScore = score
                    bestRoad = road
                    bestSegIdx = i
                    bestSegT = t
                    bestReversed = useRev
                }
            }
        }

        let effectiveCourse: Double
        if let road = bestRoad {
            ctxOut.isOneWay = road.isOneWay
            ctxOut.isMajor = road.isMajor
            ctxOut.isBridge = road.isBridge
            ctxOut.isTunnel = road.isTunnel
            ctxOut.highwayType = road.highwayType
            ctxOut.turnLanes = !road.turnLanes.isEmpty ? road.turnLanes : snap.osmTurnLanes
            ctxOut.opposingLaneCount = road.isOneWay ? 0 : max(1, min(2, max(1, road.lanes / 2)))

            let a = road.coordinates[bestSegIdx]
            let b = road.coordinates[bestSegIdx + 1]
            let segB = bearingDeg(from: a, to: b)
            effectiveCourse = hasCourse ? course : (bestReversed ? (segB + 180.0).truncatingRemainder(dividingBy: 360.0) : segB)

            // Walk 55m ahead along the matched polyline to estimate real upcoming road curvature
            var walked: Double = 0
            var lookCoord = OsmCoord(
                latitude: a.latitude + bestSegT * (b.latitude - a.latitude),
                longitude: a.longitude + bestSegT * (b.longitude - a.longitude)
            )
            var aheadCoord = lookCoord
            let targetWalkM = 58.0
            if !bestReversed {
                var idx = bestSegIdx
                while idx < road.coordinates.count - 1 && walked < targetWalkM {
                    let next = road.coordinates[idx + 1]
                    let stepM = hypot(
                        (next.longitude - lookCoord.longitude) * 111320.0 * cosLat,
                        (next.latitude - lookCoord.latitude) * 111320.0
                    )
                    walked += stepM
                    lookCoord = next
                    aheadCoord = next
                    idx += 1
                }
            } else {
                var idx = bestSegIdx
                while idx >= 0 && walked < targetWalkM {
                    let next = road.coordinates[idx]
                    let stepM = hypot(
                        (next.longitude - lookCoord.longitude) * 111320.0 * cosLat,
                        (next.latitude - lookCoord.latitude) * 111320.0
                    )
                    walked += stepM
                    lookCoord = next
                    aheadCoord = next
                    idx -= 1
                }
            }
            if walked >= 18.0 {
                let startC = OsmCoord(latitude: userCoord.latitude, longitude: userCoord.longitude)
                let aheadB = bearingDeg(from: startC, to: aheadCoord)
                let deltaDeg = signedAngleDelta(from: effectiveCourse, to: aheadB)
                ctxOut.osmCurvature = CGFloat(max(-1.0, min(1.0, deltaDeg / 36.0)))
            }
        } else {
            effectiveCourse = course >= 0 ? course : 0
            ctxOut.turnLanes = snap.osmTurnLanes
            ctxOut.isOneWay = (snap.speedLimitKmh >= 80)
            ctxOut.opposingLaneCount = ctxOut.isOneWay ? 0 : 1
        }

        // 2. Scan upcoming OSM zebra crosswalks & traffic signals within 10..115m ahead along heading
        var nearestCw: CGFloat? = nil
        var hasSignal = false
        for f in snap.osmSuperMapFeatures {
            let dx = (f.longitude - userCoord.longitude) * 111320.0 * cosLat
            let dy = (f.latitude - userCoord.latitude) * 111320.0
            let dist = hypot(dx, dy)
            guard dist >= 9.0 && dist <= 115.0 else { continue }
            let fBearing = atan2(dx, dy) * 180.0 / .pi
            let normFB = fBearing >= 0 ? fBearing : fBearing + 360.0
            let angDiff = abs(signedAngleDelta(from: effectiveCourse, to: normFB))
            if angDiff <= 32.0 {
                let dCG = CGFloat(dist)
                if nearestCw == nil || dCG < nearestCw! {
                    nearestCw = dCG
                }
                if f.kind == .trafficSignal {
                    hasSignal = true
                }
            }
        }
        ctxOut.upcomingCrosswalkDistM = nearestCw
        ctxOut.hasTrafficSignalAhead = hasSignal

        // 3. Detect real OSM side-street branches ahead (15m..110m)
        let activeId = bestRoad?.id ?? -1
        let forwardRad = effectiveCourse * .pi / 180.0
        let fwdX = sin(forwardRad)
        let fwdY = cos(forwardRad)
        let rightX = cos(forwardRad)
        let rightY = -sin(forwardRad)

        var branches: [AdasSideBranch] = []
        for road in snap.osmRoadGeometries where road.id != activeId && !road.isTunnel && road.coordinates.count >= 2 {
            // Check start & end vertices of neighboring roads that join near our forward centerline
            for endIdx in [0, road.coordinates.count - 1] {
                let c = road.coordinates[endIdx]
                let rx = (c.longitude - userCoord.longitude) * 111320.0 * cosLat
                let ry = (c.latitude - userCoord.latitude) * 111320.0
                let alongM = rx * fwdX + ry * fwdY
                let lateralM = rx * rightX + ry * rightY
                guard alongM >= 14.0 && alongM <= 110.0 && abs(lateralM) <= 14.0 else { continue }

                let other = road.coordinates[endIdx == 0 ? 1 : (road.coordinates.count - 2)]
                let outBearing = bearingDeg(from: c, to: other)
                let delta = signedAngleDelta(from: effectiveCourse, to: outBearing)
                let side: Int
                if delta >= -135.0 && delta <= -35.0 {
                    side = -1
                } else if delta >= 35.0 && delta <= 135.0 {
                    side = 1
                } else {
                    continue
                }
                let distCG = CGFloat(alongM)
                if !branches.contains(where: { $0.side == side && abs($0.distM - distCG) < 18.0 }) {
                    let wM = CGFloat(max(5.8, min(11.0, Double(max(1, road.lanes)) * 3.3)))
                    branches.append(AdasSideBranch(distM: distCG, side: side, widthM: wM))
                }
            }
            if branches.count >= 4 { break }
        }
        ctxOut.upcomingBranches = branches.sorted { $0.distM > $1.distM }
        cachedOsmContext = ctxOut
    }

    // MARK: - True 3D World Helpers (Polygon Projection, Skyline, Terrain, Side Roads, Asphalt)
    private func drawGroundQuad(
        ctx: CGContext,
        cam: Adas3DCamera,
        x0Near: CGFloat, x1Near: CGFloat, zNear: CGFloat,
        x0Far: CGFloat, x1Far: CGFloat, zFar: CGFloat,
        heightM: CGFloat = 0
    ) {
        let p0 = cam.project(xM: x0Near, heightM: heightM, zM: zNear)
        let p1 = cam.project(xM: x1Near, heightM: heightM, zM: zNear)
        let p2 = cam.project(xM: x1Far, heightM: heightM, zM: zFar)
        let p3 = cam.project(xM: x0Far, heightM: heightM, zM: zFar)
        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.addLine(to: p3)
        ctx.closePath()
        ctx.fillPath()
    }

    private func drawGroundPolygon(ctx: CGContext, cam: Adas3DCamera, pts: [(CGFloat, CGFloat)], heightM: CGFloat = 0) {
        guard pts.count >= 3 else { return }
        ctx.beginPath()
        let first = cam.project(xM: pts[0].0, heightM: heightM, zM: pts[0].1)
        ctx.move(to: first)
        for i in 1..<pts.count {
            let p = cam.project(xM: pts[i].0, heightM: heightM, zM: pts[i].1)
            ctx.addLine(to: p)
        }
        ctx.closePath()
        ctx.fillPath()
    }

    private func build3DRibbonPath(
        cam: Adas3DCamera,
        leftXM: CGFloat,
        rightXM: CGFloat,
        zStart: CGFloat,
        zEnd: CGFloat,
        heightM: CGFloat = 0,
        steps: Int = 20
    ) -> UIBezierPath {
        let path = UIBezierPath()
        let z0 = max(cam.nearZ * 0.85, min(zStart, zEnd))
        let z1 = max(z0 + 0.5, max(zStart, zEnd))
        // Sample quadratically denser in foreground for silky curves
        var zs: [CGFloat] = []
        zs.reserveCapacity(steps + 1)
        for s in 0...steps {
            let u = CGFloat(s) / CGFloat(steps)
            let z = z0 + (z1 - z0) * (u * u)
            zs.append(z)
        }
        path.move(to: cam.project(xM: leftXM, heightM: heightM, zM: zs[0]))
        for i in 1..<zs.count {
            path.addLine(to: cam.project(xM: leftXM, heightM: heightM, zM: zs[i]))
        }
        for i in stride(from: zs.count - 1, through: 0, by: -1) {
            path.addLine(to: cam.project(xM: rightXM, heightM: heightM, zM: zs[i]))
        }
        path.close()
        return path
    }

    private func drawSkylineRidge(ctx: CGContext, width w: CGFloat, horizonY: CGFloat, isLandscape: Bool, isNightGlow: Bool) {
        ctx.saveGState()
        let ridgePath = UIBezierPath()
        ridgePath.move(to: CGPoint(x: 0, y: horizonY))
        let ridgePts: [(CGFloat, CGFloat)] = [
            (0.00, 11), (0.07, 19), (0.14, 12), (0.22, 25), (0.29, 15),
            (0.38, 9), (0.46, 16), (0.54, 8), (0.63, 21), (0.71, 12),
            (0.80, 23), (0.89, 14), (1.00, 16)
        ]
        for (fx, fh) in ridgePts {
            ridgePath.addLine(to: CGPoint(x: w * fx, y: horizonY - fh * (isLandscape ? 0.78 : 1.0)))
        }
        ridgePath.addLine(to: CGPoint(x: w, y: horizonY))
        ridgePath.close()
        ctx.setFillColor(
            (isNightGlow
                ? UIColor(red: 15/255, green: 27/255, blue: 48/255, alpha: 0.76)
                : UIColor(red: 186/255, green: 204/255, blue: 224/255, alpha: 0.56)).cgColor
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
                ctx.fill(CGRect(x: w * fx, y: horizonY - fh * (isLandscape ? 0.78 : 1.0), width: 2.0, height: 1.8))
            }
        }
        ctx.restoreGState()
    }

    private func draw3DTerrainAndSideRoads(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        branches: [AdasSideBranch],
        isDark: Bool,
        isNightGlow: Bool,
        isExpressway: Bool
    ) {
        guard !isHudMirrorMode else { return }

        ctx.saveGState()
        // 1. Subtle 3D Cartographic Perspective Ground Grid & Urban Land Blocks
        let gridColor = isDark
            ? UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: 0.055)
            : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.16)
        ctx.setStrokeColor(gridColor.cgColor)
        ctx.setLineWidth(0.75)
        let gridSpacingZ: CGFloat = 18.0
        let gridOffset = worldScrollMeters.truncatingRemainder(dividingBy: gridSpacingZ)
        var gz: CGFloat = gridSpacingZ - gridOffset
        while gz < 125.0 {
            if gz >= cam.nearZ {
                let y = cam.groundY(atZ: gz)
                let fade = cam.distanceFade(atZ: gz, fadeStartZ: 45.0)
                ctx.setStrokeColor(gridColor.withAlphaComponent((isDark ? 0.06 : 0.16) * fade).cgColor)
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: cam.width, y: y))
                ctx.strokePath()
            }
            gz += gridSpacingZ
        }

        // 2. Sidewalk Strips & Soft Grass Verges flanking the outer curbs (true 3D perspective ribbons)
        let sidewalkW: CGFloat = isExpressway ? 1.4 : 3.2
        let vergeW: CGFloat = 3.8
        let sidewalkColor = isDark
            ? UIColor(red: 23/255, green: 31/255, blue: 46/255, alpha: 0.96)
            : UIColor(red: 229/255, green: 235/255, blue: 242/255, alpha: 0.96)
        let vergeColor = isDark
            ? UIColor(red: 14/255, green: 33/255, blue: 34/255, alpha: 0.65)
            : UIColor(red: 196/255, green: 217/255, blue: 198/255, alpha: 0.68)

        let leftVerge = build3DRibbonPath(cam: cam, leftXM: roadLeftXM - sidewalkW - vergeW, rightXM: roadLeftXM - sidewalkW, zStart: cam.nearZ, zEnd: cam.farZ)
        let rightVerge = build3DRibbonPath(cam: cam, leftXM: roadRightXM + sidewalkW, rightXM: roadRightXM + sidewalkW + vergeW, zStart: cam.nearZ, zEnd: cam.farZ)
        ctx.setFillColor(vergeColor.cgColor)
        ctx.addPath(leftVerge.cgPath)
        ctx.addPath(rightVerge.cgPath)
        ctx.fillPath()

        let leftSidewalk = build3DRibbonPath(cam: cam, leftXM: roadLeftXM - sidewalkW, rightXM: roadLeftXM, zStart: cam.nearZ, zEnd: cam.farZ)
        let rightSidewalk = build3DRibbonPath(cam: cam, leftXM: roadRightXM, rightXM: roadRightXM + sidewalkW, zStart: cam.nearZ, zEnd: cam.farZ)
        ctx.setFillColor(sidewalkColor.cgColor)
        ctx.addPath(leftSidewalk.cgPath)
        ctx.addPath(rightSidewalk.cgPath)
        ctx.fillPath()

        // Subtle sidewalk paving joint lines every 6m in Z
        let jointSpacing: CGFloat = 6.0
        let jointOff = worldScrollMeters.truncatingRemainder(dividingBy: jointSpacing)
        var jz: CGFloat = jointSpacing - jointOff
        let jointCol = isDark
            ? UIColor.white.withAlphaComponent(0.06)
            : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.34)
        while jz < 75.0 {
            if jz >= cam.nearZ {
                let fade = cam.distanceFade(atZ: jz, fadeStartZ: 34.0)
                ctx.setStrokeColor(jointCol.withAlphaComponent((isDark ? 0.06 : 0.34) * fade).cgColor)
                ctx.setLineWidth(max(0.6, cam.pxPerMeter(atZ: jz) * 0.04))
                let l0 = cam.project(xM: roadLeftXM - sidewalkW, zM: jz)
                let l1 = cam.project(xM: roadLeftXM, zM: jz)
                ctx.move(to: l0); ctx.addLine(to: l1)
                let r0 = cam.project(xM: roadRightXM, zM: jz)
                let r1 = cam.project(xM: roadRightXM + sidewalkW, zM: jz)
                ctx.move(to: r0); ctx.addLine(to: r1)
                ctx.strokePath()
            }
            jz += jointSpacing
        }

        // 3. True 3D Branching Side-Roads / Intersections from OSM (welded seamlessly into main highway)
        let branchAsphalt = isDark
            ? UIColor(red: 30/255, green: 38/255, blue: 52/255, alpha: 0.98)
            : UIColor(red: 82/255, green: 92/255, blue: 106/255, alpha: 0.98)
        let branchCurb = isDark
            ? UIColor(red: 56/255, green: 71/255, blue: 94/255, alpha: 0.90)
            : UIColor(red: 238/255, green: 242/255, blue: 246/255, alpha: 0.95)
        let branchCenterYellow = UIColor(red: 245/255, green: 184/255, blue: 46/255, alpha: 0.85)

        for br in branches {
            let zNear = max(cam.nearZ, br.distM - br.widthM * 0.5)
            let zFar = min(cam.farZ - 4.0, br.distM + br.widthM * 0.5)
            guard zFar > zNear + 1.5 else { continue }
            let fade = cam.distanceFade(atZ: br.distM, fadeStartZ: 72.0)
            guard fade > 0.08 else { continue }

            let innerX = br.side < 0 ? (roadLeftXM + 0.6) : (roadRightXM - 0.6)
            let outerX = br.side < 0 ? (roadLeftXM - 46.0) : (roadRightXM + 46.0)
            let x0 = min(innerX, outerX)
            let x1 = max(innerX, outerX)

            // Outer curb lips flanking the side road
            ctx.setFillColor(branchCurb.withAlphaComponent(0.90 * fade).cgColor)
            drawGroundQuad(ctx: ctx, cam: cam, x0Near: x0, x1Near: x1, zNear: zNear - 0.55, x0Far: x0, x1Far: x1, zFar: zFar + 0.55)

            // Side-road asphalt deck
            ctx.setFillColor(branchAsphalt.withAlphaComponent(0.98 * fade).cgColor)
            drawGroundQuad(ctx: ctx, cam: cam, x0Near: x0, x1Near: x1, zNear: zNear, x0Far: x0, x1Far: x1, zFar: zFar)

            // Branching road yellow dashed centerline extending out
            let midZ = (zNear + zFar) * 0.5
            ctx.setFillColor(branchCenterYellow.withAlphaComponent(0.82 * fade).cgColor)
            for seg in 0..<5 {
                let d0 = CGFloat(seg) * 5.5 + 1.8
                let d1 = d0 + 2.8
                let bx0 = br.side < 0 ? (roadLeftXM - d1) : (roadRightXM + d0)
                let bx1 = br.side < 0 ? (roadLeftXM - d0) : (roadRightXM + d1)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: bx0, x1Near: bx1, zNear: midZ - 0.10, x0Far: bx0, x1Far: bx1, zFar: midZ + 0.10)
            }
        }
        ctx.restoreGState()
    }

    private func draw3DAsphaltDeck(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        forwardLeftXM: CGFloat,
        forwardRightXM: CGFloat,
        laneCount: Int,
        opposingLanes: Int,
        medianGapM: CGFloat,
        isDark: Bool,
        isExpressway: Bool
    ) {
        let roadPath = build3DRibbonPath(cam: cam, leftXM: roadLeftXM, rightXM: roadRightXM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 24)
        ctx.saveGState()
        ctx.addPath(roadPath.cgPath)
        ctx.clip()

        let asphaltColors: [CGColor] = isHudMirrorMode
            ? [
                UIColor(red: 12/255, green: 16/255, blue: 24/255, alpha: 1).cgColor,
                UIColor(red: 18/255, green: 24/255, blue: 34/255, alpha: 1).cgColor,
                UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1).cgColor
              ]
            : (isDark
                ? [
                    UIColor(red: 22/255, green: 30/255, blue: 44/255, alpha: 1).cgColor,
                    UIColor(red: 33/255, green: 42/255, blue: 58/255, alpha: 1).cgColor,
                    UIColor(red: 25/255, green: 32/255, blue: 46/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 108/255, green: 118/255, blue: 132/255, alpha: 1).cgColor,
                    UIColor(red: 82/255, green: 92/255, blue: 106/255, alpha: 1).cgColor,
                    UIColor(red: 66/255, green: 75/255, blue: 89/255, alpha: 1).cgColor
                  ])
        if let roadGrad = CGGradient(colorsSpace: rgbColorSpace, colors: asphaltColors as CFArray, locations: [0, 0.52, 1]) {
            ctx.drawLinearGradient(roadGrad, start: CGPoint(x: cam.centerX, y: cam.horizonY), end: CGPoint(x: cam.centerX, y: cam.height), options: [])
        }

        // Subtle distinct outer emergency shoulder asphalt tone
        let shoulderTint = isDark
            ? UIColor(red: 15/255, green: 21/255, blue: 33/255, alpha: 0.42)
            : UIColor(red: 52/255, green: 60/255, blue: 72/255, alpha: 0.24)
        ctx.setFillColor(shoulderTint.cgColor)
        let rightShoulderPath = build3DRibbonPath(cam: cam, leftXM: forwardRightXM, rightXM: roadRightXM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
        let leftEdgeEndXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM
        let leftShoulderPath = build3DRibbonPath(cam: cam, leftXM: roadLeftXM, rightXM: leftEdgeEndXM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
        ctx.addPath(rightShoulderPath.cgPath)
        ctx.addPath(leftShoulderPath.cgPath)
        ctx.fillPath()

        // Opposing carriageway slightly cooler/darker tint so forward lanes pop immediately
        if opposingLanes > 0 {
            let oppTint = isDark
                ? UIColor.black.withAlphaComponent(0.20)
                : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.14)
            ctx.setFillColor(oppTint.cgColor)
            let oppPath = build3DRibbonPath(cam: cam, leftXM: leftEdgeEndXM, rightXM: forwardLeftXM - medianGapM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
            ctx.addPath(oppPath.cgPath)
            ctx.fillPath()
        }

        // Realistic subtle tire-track wear strips inside each forward lane (gives tactile 3D road texture!)
        if !isHudMirrorMode {
            let trackColor = isDark
                ? UIColor.black.withAlphaComponent(0.14)
                : UIColor(red: 38/255, green: 46/255, blue: 58/255, alpha: 0.16)
            ctx.setFillColor(trackColor.cgColor)
            for laneIdx in 0..<laneCount {
                let lc = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                for wheelOff in [CGFloat(-0.82), CGFloat(0.82)] {
                    let strip = build3DRibbonPath(
                        cam: cam,
                        leftXM: lc + wheelOff - 0.28,
                        rightXM: lc + wheelOff + 0.28,
                        zStart: cam.nearZ,
                        zEnd: 95.0,
                        steps: 14
                    )
                    ctx.addPath(strip.cgPath)
                }
            }
            ctx.fillPath()

            // Subtle fine road-surface light sheen in center of each lane
            let sheenCol = isDark
                ? UIColor.white.withAlphaComponent(0.025)
                : UIColor.white.withAlphaComponent(0.05)
            ctx.setFillColor(sheenCol.cgColor)
            for laneIdx in 0..<laneCount {
                let lc = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let strip = build3DRibbonPath(cam: cam, leftXM: lc - 0.45, rightXM: lc + 0.45, zStart: cam.nearZ, zEnd: 80.0, steps: 12)
                ctx.addPath(strip.cgPath)
            }
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    private func draw3DEgoLaneCarpet(
        ctx: CGContext,
        cam: Adas3DCamera,
        egoLaneIndex: Int,
        glowBase: UIColor,
        isDark: Bool
    ) {
        let leftXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex)) + 0.14
        let rightXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex + 1)) - 0.14
        let ribbonPath = build3DRibbonPath(cam: cam, leftXM: leftXM, rightXM: rightXM, zStart: cam.nearZ, zEnd: 115.0, steps: 20)

        ctx.saveGState()
        ctx.addPath(ribbonPath.cgPath)
        ctx.clip()
        let ribbonColors: [CGColor] = [
            glowBase.withAlphaComponent(0.0).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.16 : 0.19).cgColor,
            glowBase.withAlphaComponent(isDark ? 0.28 : 0.30).cgColor
        ]
        if let rGrad = CGGradient(colorsSpace: rgbColorSpace, colors: ribbonColors as CFArray, locations: [0, 0.45, 1]) {
            ctx.drawLinearGradient(rGrad, start: CGPoint(x: cam.centerX, y: cam.horizonY), end: CGPoint(x: cam.centerX, y: cam.height), options: [])
        }
        ctx.restoreGState()

        // Crisp translucent holographic side-rail edges framing the ego lane carpet
        ctx.saveGState()
        for railXM in [leftXM + 0.06, rightXM - 0.06] {
            let railPath = build3DRibbonPath(cam: cam, leftXM: railXM - 0.045, rightXM: railXM + 0.045, zStart: cam.nearZ, zEnd: 88.0, steps: 18)
            ctx.setFillColor(glowBase.withAlphaComponent(isDark ? 0.44 : 0.42).cgColor)
            ctx.addPath(railPath.cgPath)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    // MARK: - Detailed QCVN 41:2019 3D Lane Markings (Double Yellow, Dashed->Solid, Cat's Eyes, Gore Chevrons)
    private func draw3DDetailedLaneMarkings(
        ctx: CGContext,
        cam: Adas3DCamera,
        laneCount: Int,
        opposingLanes: Int,
        egoLaneIndex: Int,
        forwardLeftXM: CGFloat,
        forwardRightXM: CGFloat,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        medianGapM: CGFloat,
        isOneWay: Bool,
        isExpressway: Bool,
        isDark: Bool,
        isNightGlow: Bool,
        beamMaxZ: CGFloat,
        beamBoost: CGFloat,
        crosswalkZ: CGFloat?,
        branches: [AdasSideBranch],
        ldwDirection: Int
    ) {
        let whitePaint = isDark
            ? UIColor(red: 244/255, green: 248/255, blue: 255/255, alpha: 0.94)
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.96)
        let yellowPaint = UIColor(red: 250/255, green: 194/255, blue: 42/255, alpha: 0.96)

        func isInsideBranchGap(zM: CGFloat, side: Int) -> Bool {
            branches.contains { $0.side == side && abs(zM - $0.distM) < ($0.widthM * 0.56) }
        }
        func isInsideCrosswalk(zM: CGFloat) -> Bool {
            guard let cwZ = crosswalkZ else { return false }
            return zM >= (cwZ - 2.2) && zM <= (cwZ + 3.2)
        }
        func inSolidApproachZone(zM: CGFloat) -> Bool {
            if let cwZ = crosswalkZ, zM >= max(cam.nearZ, cwZ - 28.0) && zM <= (cwZ - 2.4) {
                return true
            }
            for br in branches {
                if zM >= max(cam.nearZ, br.distM - 24.0) && zM <= (br.distM - br.widthM * 0.55) {
                    return true
                }
            }
            return false
        }

        // Helper: draws a segmented continuous 3D line ribbon that breaks cleanly at intersections/crosswalks
        func drawSolid3DLine(atXM xM: CGFloat, halfWidthM: CGFloat, color: UIColor, breakSide: Int? = nil, skipCrosswalk: Bool = true) {
            let stepCount = 34
            for i in 0..<stepCount {
                let u0 = CGFloat(i) / CGFloat(stepCount)
                let u1 = CGFloat(i + 1) / CGFloat(stepCount)
                let z0 = cam.nearZ + (cam.farZ - cam.nearZ) * (u0 * u0)
                let z1 = cam.nearZ + (cam.farZ - cam.nearZ) * (u1 * u1)
                let zMid = (z0 + z1) * 0.5
                if skipCrosswalk && isInsideCrosswalk(zM: zMid) { continue }
                if let side = breakSide, isInsideBranchGap(zM: zMid, side: side) { continue }
                let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 74.0)
                let lit: CGFloat = (beamMaxZ > 0 && zMid <= beamMaxZ) ? beamBoost : 0
                let alpha = min(0.99, (0.90 + lit) * fade)
                guard alpha > 0.03 else { continue }
                ctx.setFillColor(color.withAlphaComponent(alpha).cgColor)
                // Enforce minimum 0.9pt visual width in distance so lines never vanish to jagged 0px speckles
                let minHalfM = max(halfWidthM, 0.48 / max(0.25, cam.pxPerMeter(atZ: zMid)))
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: xM - minHalfM, x1Near: xM + minHalfM, zNear: z0, x0Far: xM - minHalfM, x1Far: xM + minHalfM, zFar: z1)
            }
        }

        // Helper: draws a metric 3D dashed line (3.0m dash / 5.0m gap) with automatic solid-approach transition!
        func drawDashed3DLine(atXM xM: CGFloat, halfWidthM: CGFloat, color: UIColor, dashLenM: CGFloat = 3.0, gapLenM: CGFloat = 5.0, solidBeforeJunction: Bool = true) {
            let period = dashLenM + gapLenM
            let phase = worldScrollMeters.truncatingRemainder(dividingBy: period)
            var zStart = -phase
            while zStart < cam.farZ - 4.0 {
                let z0 = max(cam.nearZ, zStart)
                let z1 = min(cam.farZ - 2.0, zStart + dashLenM)
                if z1 > z0 + 0.15 {
                    let zMid = (z0 + z1) * 0.5
                    if !isInsideCrosswalk(zM: zMid) && !(solidBeforeJunction && inSolidApproachZone(zM: zMid)) {
                        let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 70.0)
                        let lit: CGFloat = (beamMaxZ > 0 && zMid <= beamMaxZ) ? beamBoost : 0
                        let alpha = min(0.99, (0.92 + lit) * fade)
                        if alpha > 0.04 {
                            let minHalfM = max(halfWidthM, 0.45 / max(0.25, cam.pxPerMeter(atZ: zMid)))
                            ctx.setFillColor(color.withAlphaComponent(alpha).cgColor)
                            drawGroundQuad(ctx: ctx, cam: cam, x0Near: xM - minHalfM, x1Near: xM + minHalfM, zNear: z0, x0Far: xM - minHalfM, x1Far: xM + minHalfM, zFar: z1)
                        }
                    }
                }
                zStart += period
            }

            // Solid approach line (Vạch 2.2 QCVN — cấm chuyển làn trước giao lộ / vạch người đi bộ!)
            if solidBeforeJunction {
                let approachSteps = 22
                for i in 0..<approachSteps {
                    let u0 = CGFloat(i) / CGFloat(approachSteps)
                    let u1 = CGFloat(i + 1) / CGFloat(approachSteps)
                    let z0 = cam.nearZ + (95.0 - cam.nearZ) * (u0 * u0)
                    let z1 = cam.nearZ + (95.0 - cam.nearZ) * (u1 * u1)
                    let zMid = (z0 + z1) * 0.5
                    guard inSolidApproachZone(zM: zMid) && !isInsideCrosswalk(zM: zMid) else { continue }
                    let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 68.0)
                    let alpha = min(0.98, 0.94 * fade)
                    guard alpha > 0.04 else { continue }
                    let minHalfM = max(halfWidthM, 0.45 / max(0.25, cam.pxPerMeter(atZ: zMid)))
                    ctx.setFillColor(color.withAlphaComponent(alpha).cgColor)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: xM - minHalfM, x1Near: xM + minHalfM, zNear: z0, x0Far: xM - minHalfM, x1Far: xM + minHalfM, zFar: z1)
                }
            }
        }

        ctx.saveGState()

        // 1. Right Outer Solid White Edge Line (Vạch 3.1a QCVN)
        drawSolid3DLine(atXM: forwardRightXM, halfWidthM: 0.11, color: whitePaint, breakSide: 1, skipCrosswalk: false)

        // 2. Shoulder Diagonal Safety Hatching (Vạch xương cá / kênh hóa) along expressway outer emergency shoulder
        if isExpressway && !isHudMirrorMode {
            let hatchPeriod: CGFloat = 6.5
            let hOff = worldScrollMeters.truncatingRemainder(dividingBy: hatchPeriod)
            var hz = hatchPeriod - hOff
            while hz < 85.0 {
                if hz >= cam.nearZ && !isInsideBranchGap(zM: hz, side: 1) {
                    let fade = cam.distanceFade(atZ: hz, fadeStartZ: 48.0)
                    if fade > 0.06 {
                        ctx.setFillColor(whitePaint.withAlphaComponent(0.32 * fade).cgColor)
                        let pts: [(CGFloat, CGFloat)] = [
                            (forwardRightXM + 0.18, hz),
                            (forwardRightXM + 0.18, hz + 0.48),
                            (roadRightXM - 0.16, hz + 1.55),
                            (roadRightXM - 0.16, hz + 1.07)
                        ]
                        drawGroundPolygon(ctx: ctx, cam: cam, pts: pts)
                    }
                }
                hz += hatchPeriod
            }
        }

        // 3. Centerline / Left Carriageway Boundary (QCVN 1.1 / 1.3 / 3D Median)
        if isOneWay {
            // Vietnamese Expressway / One-Way Boulevard: crisp Solid Yellow Left Edge Line
            drawSolid3DLine(atXM: forwardLeftXM, halfWidthM: 0.11, color: yellowPaint, breakSide: -1, skipCrosswalk: false)
        } else {
            let leftOuterCarriageXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM
            drawSolid3DLine(atXM: leftOuterCarriageXM, halfWidthM: 0.10, color: whitePaint.withAlphaComponent(0.84), breakSide: -1, skipCrosswalk: false)

            let centerXM = forwardLeftXM - medianGapM * 0.5
            if isExpressway || laneCount >= 3 {
                // Double Solid Yellow Centerline (Vạch 1.3 QCVN — cấm đè vạch, phân chia 2 chiều)
                let sep: CGFloat = 0.17
                drawSolid3DLine(atXM: centerXM - sep, halfWidthM: 0.085, color: yellowPaint, skipCrosswalk: true)
                drawSolid3DLine(atXM: centerXM + sep, halfWidthM: 0.085, color: yellowPaint, skipCrosswalk: true)

                // Raised 3D Concrete Jersey Median Strip on Expressways / Major Bridges
                if isExpressway && !isHudMirrorMode {
                    let medianTopCol = isDark
                        ? UIColor(red: 94/255, green: 109/255, blue: 130/255, alpha: 0.92)
                        : UIColor(red: 218/255, green: 224/255, blue: 232/255, alpha: 0.96)
                    let medianSideCol = isDark
                        ? UIColor(red: 48/255, green: 59/255, blue: 76/255, alpha: 0.96)
                        : UIColor(red: 148/255, green: 158/255, blue: 172/255, alpha: 0.96)
                    let mSteps = 22
                    for i in stride(from: mSteps - 1, through: 0, by: -1) {
                        let u0 = CGFloat(i) / CGFloat(mSteps)
                        let u1 = CGFloat(i + 1) / CGFloat(mSteps)
                        let z0 = cam.nearZ + (110.0 - cam.nearZ) * (u0 * u0)
                        let z1 = cam.nearZ + (110.0 - cam.nearZ) * (u1 * u1)
                        let zMid = (z0 + z1) * 0.5
                        if isInsideCrosswalk(zM: zMid) || isInsideBranchGap(zM: zMid, side: -1) { continue }
                        let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 68.0)
                        guard fade > 0.06 else { continue }
                        // Right-facing vertical wall (facing ego driver)
                        let pB0 = cam.project(xM: centerXM + 0.14, heightM: 0.0, zM: z0)
                        let pB1 = cam.project(xM: centerXM + 0.14, heightM: 0.0, zM: z1)
                        let pT1 = cam.project(xM: centerXM + 0.10, heightM: 0.42, zM: z1)
                        let pT0 = cam.project(xM: centerXM + 0.10, heightM: 0.42, zM: z0)
                        ctx.setFillColor(medianSideCol.withAlphaComponent(fade).cgColor)
                        ctx.beginPath()
                        ctx.move(to: pB0); ctx.addLine(to: pB1); ctx.addLine(to: pT1); ctx.addLine(to: pT0); ctx.closePath()
                        ctx.fillPath()
                        // Top cap
                        ctx.setFillColor(medianTopCol.withAlphaComponent(fade).cgColor)
                        drawGroundQuad(ctx: ctx, cam: cam, x0Near: centerXM - 0.10, x1Near: centerXM + 0.10, zNear: z0, x0Far: centerXM - 0.10, x1Far: centerXM + 0.10, zFar: z1, heightM: 0.42)
                    }
                }
            } else {
                // Standard 2-lane two-way road: Dashed Yellow Centerline (Vạch 1.1 QCVN) -> Solid Yellow approaching junction
                drawDashed3DLine(atXM: centerXM, halfWidthM: 0.095, color: yellowPaint, dashLenM: 3.0, gapLenM: 4.5, solidBeforeJunction: true)
            }

            // Opposing carriageway internal dashed white dividers (if >= 2 opposing lanes)
            if opposingLanes >= 2 {
                for k in 1..<opposingLanes {
                    let oppDivXM = forwardLeftXM - medianGapM - CGFloat(k) * cam.laneWidthM
                    drawDashed3DLine(atXM: oppDivXM, halfWidthM: 0.085, color: whitePaint.withAlphaComponent(0.72), dashLenM: 3.0, gapLenM: 5.0, solidBeforeJunction: false)
                }
            }
        }

        // 4. Same-Direction Forward Lane Dividers (Vạch 2.1 -> Vạch 2.2 before intersections!)
        for laneIdx in 1..<laneCount {
            let divXM = cam.laneSlotXMeters(CGFloat(laneIdx))
            drawDashed3DLine(atXM: divXM, halfWidthM: 0.095, color: whitePaint, dashLenM: 3.0, gapLenM: 5.0, solidBeforeJunction: true)
        }

        // 5. 3D Cat's-Eye Reflective Road Studs (Đinh phản quang mắt mèo 3D) along lane lines & edges
        if !isHudMirrorMode {
            let studPeriod: CGFloat = 12.0
            let studOff = worldScrollMeters.truncatingRemainder(dividingBy: studPeriod)
            var sz = studPeriod - studOff
            while sz < 82.0 {
                if sz >= cam.nearZ + 0.6 && !isInsideCrosswalk(zM: sz) {
                    let fade = cam.distanceFade(atZ: sz, fadeStartZ: 48.0)
                    let ppm = cam.pxPerMeter(atZ: sz)
                    let studW = max(1.6, min(6.2, ppm * 0.15))
                    let studH = max(1.0, min(3.4, ppm * 0.07))
                    let isLit = (beamMaxZ > 0 && sz <= beamMaxZ)

                    // Collect stud x-positions & colors (white on dashed dividers, amber on left edge / centerline)
                    var studs: [(CGFloat, UIColor)] = []
                    for laneIdx in 1..<laneCount {
                        studs.append((cam.laneSlotXMeters(CGFloat(laneIdx)), UIColor(red: 224/255, green: 242/255, blue: 254/255, alpha: 1)))
                    }
                    let amberStud = UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
                    if isOneWay {
                        studs.append((forwardLeftXM, amberStud))
                    } else {
                        studs.append((forwardLeftXM - medianGapM * 0.5, amberStud))
                    }
                    if !isInsideBranchGap(zM: sz, side: 1) {
                        studs.append((forwardRightXM, UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 1)))
                    }

                    for (sxM, col) in studs {
                        let p = cam.project(xM: sxM, heightM: 0.02, zM: sz)
                        guard p.x > -6 && p.x < cam.width + 6 else { continue }
                        // Metallic housing base
                        ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.72 * fade).cgColor)
                        ctx.fill(CGRect(x: p.x - studW * 0.62, y: p.y - studH * 0.4, width: studW * 1.24, height: studH * 1.1))
                        // Bright reflective glass prism
                        let lensAlpha = min(1.0, (isNightGlow ? 0.92 : 0.76) * fade + (isLit ? 0.22 : 0))
                        ctx.setFillColor(col.withAlphaComponent(lensAlpha).cgColor)
                        ctx.fill(CGRect(x: p.x - studW * 0.45, y: p.y - studH * 0.5, width: studW * 0.90, height: studH * 0.75))

                        if isNightGlow && isLit && studW >= 2.2 {
                            ctx.saveGState()
                            ctx.setBlendMode(.screen)
                            let gCols: [CGColor] = [col.withAlphaComponent(0.50 * fade).cgColor, col.withAlphaComponent(0.0).cgColor]
                            if let gg = CGGradient(colorsSpace: rgbColorSpace, colors: gCols as CFArray, locations: [0, 1]) {
                                ctx.drawRadialGradient(gg, startCenter: p, startRadius: 0.4, endCenter: p, endRadius: studW * 1.8, options: [])
                            }
                            ctx.restoreGState()
                        }
                    }
                }
                sz += studPeriod
            }
        }

        // 6. Lane Departure Warning (LDW) glowing animated 3D rail on crossed ego boundary
        if ldwDirection != 0 {
            let ldwXM = cam.laneSlotXMeters(CGFloat(ldwDirection < 0 ? egoLaneIndex : (egoLaneIndex + 1)))
            let pulse = 0.65 + 0.35 * sin(pulsePhase * 1.4)
            let railPath = build3DRibbonPath(cam: cam, leftXM: ldwXM - 0.16, rightXM: ldwXM + 0.16, zStart: cam.nearZ, zEnd: 92.0, steps: 20)
            ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.88 * pulse).cgColor)
            ctx.addPath(railPath.cgPath)
            ctx.fillPath()
        }

        ctx.restoreGState()
    }

    // MARK: - Detailed 3D Road Surface Directional Markings (Turn Arrows, Crosswalks, Stop Bars, Speed Stencils)
    private func resolveTurnLanesForDisplay(
        laneCount: Int,
        osmTurnLanes: [String],
        navTurnDirection: Int,
        navTurnDistM: Int?
    ) -> [String] {
        var tokens: [String] = []
        if !osmTurnLanes.isEmpty {
            for k in 0..<laneCount {
                let raw = osmTurnLanes[min(k, osmTurnLanes.count - 1)].lowercased()
                tokens.append(raw.isEmpty || raw == "none" ? "through" : raw)
            }
        } else {
            // Smart Vietnam QCVN multi-lane defaults so EVERY lane displays realistic surface arrows
            switch laneCount {
            case 2:
                tokens = ["left;through", "through;right"]
            case 3:
                tokens = ["left;through", "through", "through;right"]
            default:
                tokens = ["left", "through", "through", "through;right"]
            }
        }
        // When approaching a navigation maneuver <= 250m, ensure the target edge lane reflects the turn clearly
        if navTurnDirection < 0, let d = navTurnDistM, d <= 250, !tokens.isEmpty {
            if !tokens[0].contains("left") {
                tokens[0] = (laneCount >= 3) ? "left" : "left;through"
            }
        } else if navTurnDirection > 0, let d = navTurnDistM, d <= 250, !tokens.isEmpty {
            let last = tokens.count - 1
            if !tokens[last].contains("right") {
                tokens[last] = (laneCount >= 3) ? "right" : "through;right"
            }
        }
        return tokens
    }

    private func draw3DRoadSurfaceGuidance(
        ctx: CGContext,
        cam: Adas3DCamera,
        laneCount: Int,
        opposingLanes: Int,
        egoLaneIndex: Int,
        forwardLeftXM: CGFloat,
        forwardRightXM: CGFloat,
        medianGapM: CGFloat,
        turnLanes: [String],
        speedLimitKmh: Int,
        crosswalkZ: CGFloat?,
        isRedLightOrStop: Bool,
        navTurnDirection: Int,
        navTurnDistM: Int?,
        isDark: Bool,
        isNightGlow: Bool
    ) {
        let baseWhite = isDark
            ? UIColor(red: 238/255, green: 245/255, blue: 255/255, alpha: 1)
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 1)
        let activeNavColor = UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 1)
        let navApproachActive = (navTurnDirection != 0) && ((navTurnDistM ?? 999) <= 250)

        // 1. 3D Painted Lane Turn Arrows (QCVN 9.3) in EVERY forward lane, scrolling naturally in real world meters
        let arrowSpacingM: CGFloat = 36.0
        let arrowScrollOff = worldScrollMeters.truncatingRemainder(dividingBy: arrowSpacingM)
        var arrowZs: [CGFloat] = []
        // Anchor at 17m ahead when stationary so lane markings are immediately visible & crisp!
        var az = (17.0 - arrowScrollOff).truncatingRemainder(dividingBy: arrowSpacingM)
        if az < 7.0 { az += arrowSpacingM }
        while az < 88.0 {
            let tooCloseToCw: Bool
            if let cwZ = crosswalkZ {
                tooCloseToCw = (az >= cwZ - 11.5 && az <= cwZ + 7.5)
            } else {
                tooCloseToCw = false
            }
            if !tooCloseToCw {
                arrowZs.append(az)
            }
            az += arrowSpacingM
        }
        // Always place a crisp approach arrow row 14m before an upcoming crosswalk/stop bar
        if let cwZ = crosswalkZ, cwZ - 14.0 >= 8.5 && cwZ - 14.0 <= 80.0 {
            arrowZs.append(cwZ - 14.0)
        }

        ctx.saveGState()
        for zM in arrowZs {
            let fade = cam.distanceFade(atZ: zM, fadeStartZ: 52.0)
            guard fade > 0.08 else { continue }
            for laneIdx in 0..<laneCount {
                let token = turnLanes[min(laneIdx, turnLanes.count - 1)]
                let laneCenterXM = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let isRecommendedTurnLane = navApproachActive && (
                    (navTurnDirection < 0 && laneIdx == 0) ||
                    (navTurnDirection > 0 && laneIdx == laneCount - 1)
                )
                let tint = isRecommendedTurnLane ? activeNavColor : baseWhite
                let paintAlpha = (isRecommendedTurnLane ? 0.94 : (isDark ? 0.78 : 0.86)) * fade
                draw3DPaintedLaneArrow(
                    ctx: ctx,
                    cam: cam,
                    centerXM: laneCenterXM,
                    centerZM: zM,
                    token: token,
                    color: tint.withAlphaComponent(paintAlpha),
                    isHighlighted: isRecommendedTurnLane
                )
            }

            // Subtle opposing-direction white arrow in oncoming left lane(s)
            if opposingLanes > 0 {
                for oppIdx in 0..<opposingLanes {
                    let oppCenterXM = forwardLeftXM - medianGapM - (CGFloat(oppIdx) + 0.5) * cam.laneWidthM
                    draw3DPaintedLaneArrow(
                        ctx: ctx,
                        cam: cam,
                        centerXM: oppCenterXM,
                        centerZM: zM + 6.0,
                        token: "opposing_through",
                        color: baseWhite.withAlphaComponent((isDark ? 0.42 : 0.52) * fade),
                        isHighlighted: false
                    )
                }
            }
        }
        ctx.restoreGState()

        // 2. 3D Painted Speed Limit Stencil on Asphalt (`50`, `60`, `80`, `100`, `120`)
        //    Staggered 18m away from arrows (repeats every 72m, e.g. at z ≈ 35m when parked)
        if !isHudMirrorMode && speedLimitKmh >= 30 {
            let stencilPeriod: CGFloat = 72.0
            let sOff = worldScrollMeters.truncatingRemainder(dividingBy: stencilPeriod)
            var sz = (35.0 - sOff).truncatingRemainder(dividingBy: stencilPeriod)
            if sz < 10.0 { sz += stencilPeriod }
            while sz < 76.0 {
                let clearOfCw = crosswalkZ.map { abs(sz - $0) > 16.0 } ?? true
                if clearOfCw {
                    let fade = cam.distanceFade(atZ: sz, fadeStartZ: 44.0)
                    if fade > 0.10 {
                        let egoCenterXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex) + 0.5)
                        draw3DSpeedLimitStencil(
                            ctx: ctx,
                            cam: cam,
                            centerXM: egoCenterXM,
                            centerZM: sz,
                            speedLimitKmh: speedLimitKmh,
                            alpha: (isDark ? 0.56 : 0.72) * fade,
                            isDark: isDark
                        )
                    }
                }
                sz += stencilPeriod
            }
        }

        // 3. 3D Zebra Crosswalk (Vạch 7.6), Solid Stop Line (Vạch 7.1), Pedestrian Diamond (Vạch 7.8)
        //    & Yellow Speed-Reduction Bars (Vạch sơn vàng giảm tốc)
        if let cwZ = crosswalkZ, cwZ >= 6.0 && cwZ <= 115.0 {
            draw3DCrosswalkAndStopZone(
                ctx: ctx,
                cam: cam,
                cwZ: cwZ,
                laneCount: laneCount,
                opposingLanes: opposingLanes,
                forwardLeftXM: forwardLeftXM,
                forwardRightXM: forwardRightXM,
                medianGapM: medianGapM,
                isRedLightOrStop: isRedLightOrStop,
                isDark: isDark
            )
        }
    }

    /// Projects a crisp Vietnam QCVN 9.3 road-surface directional arrow directly onto the 3D asphalt plane.
    private func draw3DPaintedLaneArrow(
        ctx: CGContext,
        cam: Adas3DCamera,
        centerXM: CGFloat,
        centerZM: CGFloat,
        token: String,
        color: UIColor,
        isHighlighted: Bool
    ) {
        let parts = Set(token.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces).lowercased() })
        let isOpposing = parts.contains("opposing_through")
        let hasThrough = parts.isEmpty || parts.contains("through") || parts.contains("none")
        let hasLeft = parts.contains("left") || parts.contains("slight_left") || parts.contains("sharp_left")
        let hasRight = parts.contains("right") || parts.contains("slight_right") || parts.contains("sharp_right")
        let hasReverse = parts.contains("reverse")

        func poly(_ localPts: [(CGFloat, CGFloat)]) {
            let worldPts = localPts.map { (centerXM + $0.0, centerZM + $0.1) }
            drawGroundPolygon(ctx: ctx, cam: cam, pts: worldPts)
        }

        ctx.saveGState()
        if isHighlighted {
            ctx.setShadow(offset: .zero, blur: 7.0, color: color.withAlphaComponent(0.75).cgColor)
        }
        ctx.setFillColor(color.cgColor)

        if isOpposing {
            // Reversed straight arrow pointing toward ego (-Z) in opposing lane
            poly([(-0.17, 2.3), (0.17, 2.3), (0.17, -0.7), (-0.17, -0.7)])
            poly([(0.0, -2.5), (-0.58, -0.55), (0.58, -0.55)])
            ctx.restoreGState()
            return
        }

        if hasThrough || (!hasLeft && !hasRight && !hasReverse) {
            // Straight shaft (QCVN 5.2m total length)
            poly([(-0.17, -2.45), (0.17, -2.45), (0.17, 0.95), (-0.17, 0.95)])
            // Crisp forward arrowhead
            poly([(0.0, 2.75), (-0.60, 0.78), (0.60, 0.78)])
        }

        if hasLeft {
            if !hasThrough {
                // Dedicated Left-Turn Arrow: straight stem + crisp angled left arm + pointed head
                poly([(-0.17, -2.40), (0.17, -2.40), (0.17, 0.55), (-0.17, 0.55)])
                poly([(-0.17, 0.10), (0.17, 0.55), (-0.52, 1.32), (-0.72, 0.86)])
                poly([(-1.12, 1.38), (-0.36, 1.72), (-0.62, 0.42)])
            } else {
                // Combined Straight + Left branch splitting from main shaft
                poly([(-0.14, -0.55), (-0.14, 0.05), (-0.66, 0.82), (-0.82, 0.34)])
                poly([(-1.16, 0.92), (-0.42, 1.18), (-0.74, -0.02)])
            }
        }

        if hasRight {
            if !hasThrough {
                // Dedicated Right-Turn Arrow
                poly([(-0.17, -2.40), (0.17, -2.40), (0.17, 0.55), (-0.17, 0.55)])
                poly([(0.17, 0.10), (-0.17, 0.55), (0.52, 1.32), (0.72, 0.86)])
                poly([(1.12, 1.38), (0.36, 1.72), (0.62, 0.42)])
            } else {
                // Combined Straight + Right branch splitting from main shaft
                poly([(0.14, -0.55), (0.14, 0.05), (0.66, 0.82), (0.82, 0.34)])
                poly([(1.16, 0.92), (0.42, 1.18), (0.74, -0.02)])
            }
        }

        if hasReverse && !hasLeft {
            // U-Turn Horseshoe Arrow
            poly([(0.16, -2.1), (0.48, -2.1), (0.48, 1.35), (0.16, 1.35)])
            poly([(-0.62, 1.05), (0.48, 1.05), (0.48, 1.65), (-0.62, 1.65)])
            poly([(-0.62, -0.45), (-0.30, -0.45), (-0.30, 1.35), (-0.62, 1.35)])
            poly([(-0.46, -1.65), (-0.96, -0.35), (0.04, -0.35)])
        }

        ctx.restoreGState()
    }

    /// Foreshortened 3D road-surface speed limit numeral painted flat onto the ego lane asphalt.
    private func draw3DSpeedLimitStencil(
        ctx: CGContext,
        cam: Adas3DCamera,
        centerXM: CGFloat,
        centerZM: CGFloat,
        speedLimitKmh: Int,
        alpha: CGFloat,
        isDark: Bool
    ) {
        let p = cam.project(xM: centerXM, zM: centerZM)
        let ppm = cam.pxPerMeter(atZ: centerZM)
        guard ppm >= 2.6 else { return }

        // Subtle painted white road-surface oval ring + elongated speed numeral
        let ringColor = UIColor.white.withAlphaComponent(alpha * 0.65)
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        // Perspective ground-plane foreshortening (~0.38 vertical compression matches chase-cam pitch!)
        ctx.scaleBy(x: 1.0, y: 0.38)

        let radius = max(12.0, min(46.0, ppm * 1.12))
        ctx.setStrokeColor(ringColor.cgColor)
        ctx.setLineWidth(max(1.5, ppm * 0.13))
        ctx.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))

        let txt = "\(speedLimitKmh)" as NSString
        let fontSize = radius * (speedLimitKmh >= 100 ? 0.88 : 1.08)
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .black)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.white.withAlphaComponent(alpha)
        ]
        let sz = txt.size(withAttributes: attrs)
        txt.draw(at: CGPoint(x: -sz.width * 0.5, y: -sz.height * 0.5), withAttributes: attrs)
        ctx.restoreGState()
    }

    /// Draws true 3D Zebra Crosswalk (QCVN 7.6), Solid Stop Line (7.1), Pedestrian Warning Diamonds (7.8)
    /// and Yellow Transverse Speed-Reduction Bars ahead of an intersection or red traffic light.
    private func draw3DCrosswalkAndStopZone(
        ctx: CGContext,
        cam: Adas3DCamera,
        cwZ: CGFloat,
        laneCount: Int,
        opposingLanes: Int,
        forwardLeftXM: CGFloat,
        forwardRightXM: CGFloat,
        medianGapM: CGFloat,
        isRedLightOrStop: Bool,
        isDark: Bool
    ) {
        let fade = cam.distanceFade(atZ: cwZ, fadeStartZ: 68.0)
        guard fade > 0.06 else { return }

        let paintWhite = UIColor.white.withAlphaComponent((isDark ? 0.90 : 0.96) * fade)
        let speedBarYellow = UIColor(red: 250/255, green: 194/255, blue: 42/255, alpha: 0.88 * fade)

        ctx.saveGState()

        // 1. Zebra Crosswalk Stripes spanning entire carriageway (QCVN 7.6: 0.45m bar, 0.45m gap, 3.8m deep)
        let cwNearZ = max(cam.nearZ, cwZ - 1.9)
        let cwFarZ = min(cam.farZ - 2.0, cwZ + 1.9)
        if cwFarZ > cwNearZ + 0.3 {
            let leftSpanXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM + 0.25
            let rightSpanXM = forwardRightXM - 0.25
            ctx.setFillColor(paintWhite.cgColor)
            var x = leftSpanXM
            while x + 0.44 <= rightSpanXM {
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: x, x1Near: x + 0.46, zNear: cwNearZ, x0Far: x, x1Far: x + 0.46, zFar: cwFarZ)
                x += 0.92
            }
        }

        // 2. Bold Solid White Stop Bar (Vạch dừng xe 7.1) across forward lanes 2.5m before crosswalk
        let stopNearZ = cwZ - 4.75
        let stopFarZ = cwZ - 4.20
        if stopNearZ >= cam.nearZ {
            let stopColor = isRedLightOrStop
                ? UIColor(red: 255/255, green: 245/255, blue: 245/255, alpha: 0.98 * fade)
                : paintWhite
            ctx.setFillColor(stopColor.cgColor)
            drawGroundQuad(
                ctx: ctx,
                cam: cam,
                x0Near: forwardLeftXM + 0.08,
                x1Near: forwardRightXM - 0.08,
                zNear: stopNearZ,
                x0Far: forwardLeftXM + 0.08,
                x1Far: forwardRightXM - 0.08,
                zFar: stopFarZ
            )
            // Subtle glowing red stop-line warning halo when red light is detected!
            if isRedLightOrStop {
                ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.30 * fade).cgColor)
                drawGroundQuad(
                    ctx: ctx,
                    cam: cam,
                    x0Near: forwardLeftXM + 0.08,
                    x1Near: forwardRightXM - 0.08,
                    zNear: stopNearZ - 0.35,
                    x0Far: forwardLeftXM + 0.08,
                    x1Far: forwardRightXM - 0.08,
                    zFar: stopFarZ + 0.35
                )
            }
        }

        // 3. Yellow Transverse Speed-Reduction Bars (Vạch sơn vàng giảm tốc trước ngã tư / đèn tín hiệu)
        if isRedLightOrStop {
            ctx.setFillColor(speedBarYellow.cgColor)
            for backM in [CGFloat(8.2), CGFloat(10.6), CGFloat(13.0)] {
                let bz0 = cwZ - backM - 0.16
                let bz1 = cwZ - backM + 0.16
                guard bz0 >= cam.nearZ && bz1 < cam.farZ else { continue }
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: forwardLeftXM + 0.25, x1Near: forwardRightXM - 0.25, zNear: bz0, x0Far: forwardLeftXM + 0.25, x1Far: forwardRightXM - 0.25, zFar: bz1)
            }
        }

        // 4. QCVN 7.8 Pedestrian-Crossing Warning Diamonds (`◊`) painted in every forward lane 16.5m before crosswalk
        let diaZ = cwZ - 16.5
        if diaZ >= cam.nearZ + 2.0 && diaZ <= 78.0 {
            let diaFade = cam.distanceFade(atZ: diaZ, fadeStartZ: 52.0)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent((isDark ? 0.80 : 0.90) * diaFade).cgColor)
            let strokeW = max(1.4, min(4.2, cam.pxPerMeter(atZ: diaZ) * 0.14))
            ctx.setLineWidth(strokeW)
            ctx.setLineJoin(.miter)
            for laneIdx in 0..<laneCount {
                let lx = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let pTop = cam.project(xM: lx, zM: diaZ + 1.65)
                let pRight = cam.project(xM: lx + 0.55, zM: diaZ)
                let pBot = cam.project(xM: lx, zM: diaZ - 1.65)
                let pLeft = cam.project(xM: lx - 0.55, zM: diaZ)
                ctx.beginPath()
                ctx.move(to: pTop)
                ctx.addLine(to: pRight)
                ctx.addLine(to: pBot)
                ctx.addLine(to: pLeft)
                ctx.closePath()
                ctx.strokePath()
            }
        }

        ctx.restoreGState()
    }

    // MARK: - True 3D Roadside Architecture (Raised Curbs, W-Beam Guardrails, Minimalist 3D City Blocks & Trees)
    private func draw3DRoadsideArchitecture(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        branches: [AdasSideBranch],
        isDark: Bool,
        isNightGlow: Bool,
        isExpressway: Bool,
        avoidSide: Int?
    ) {
        func inBranchGap(zM: CGFloat, side: Int) -> Bool {
            branches.contains { $0.side == side && abs(zM - $0.distM) < ($0.widthM * 0.62) }
        }

        ctx.saveGState()

        // 1. True 3D Raised Concrete Sidewalk Curbs (vertical face + bright sunlit top bevel)
        let curbHeightM: CGFloat = 0.22
        let curbTopWidthM: CGFloat = 0.34
        let curbFaceCol = isDark
            ? UIColor(red: 42/255, green: 54/255, blue: 74/255, alpha: 0.96)
            : UIColor(red: 136/255, green: 148/255, blue: 164/255, alpha: 0.96)
        let curbTopCol = isDark
            ? UIColor(red: 74/255, green: 90/255, blue: 114/255, alpha: 0.94)
            : UIColor(red: 236/255, green: 241/255, blue: 247/255, alpha: 0.98)

        let curbSteps = 26
        for side in [-1, 1] {
            let edgeXM = (side < 0) ? roadLeftXM : roadRightXM
            let outerXM = (side < 0) ? (roadLeftXM - curbTopWidthM) : (roadRightXM + curbTopWidthM)
            for i in stride(from: curbSteps - 1, through: 0, by: -1) {
                let u0 = CGFloat(i) / CGFloat(curbSteps)
                let u1 = CGFloat(i + 1) / CGFloat(curbSteps)
                let z0 = cam.nearZ + (125.0 - cam.nearZ) * (u0 * u0)
                let z1 = cam.nearZ + (125.0 - cam.nearZ) * (u1 * u1)
                let zMid = (z0 + z1) * 0.5
                if inBranchGap(zM: zMid, side: side) { continue }
                let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 74.0)
                guard fade > 0.05 else { continue }

                // Vertical curb wall facing the road
                let b0 = cam.project(xM: edgeXM, heightM: 0, zM: z0)
                let b1 = cam.project(xM: edgeXM, heightM: 0, zM: z1)
                let t1 = cam.project(xM: edgeXM, heightM: curbHeightM, zM: z1)
                let t0 = cam.project(xM: edgeXM, heightM: curbHeightM, zM: z0)
                ctx.setFillColor(curbFaceCol.withAlphaComponent(fade).cgColor)
                ctx.beginPath()
                ctx.move(to: b0); ctx.addLine(to: b1); ctx.addLine(to: t1); ctx.addLine(to: t0); ctx.closePath()
                ctx.fillPath()

                // Raised top cap
                ctx.setFillColor(curbTopCol.withAlphaComponent(fade).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: min(edgeXM, outerXM), x1Near: max(edgeXM, outerXM), zNear: z0, x0Far: min(edgeXM, outerXM), x1Far: max(edgeXM, outerXM), zFar: z1, heightM: curbHeightM)
            }
        }

        // 2. 3D Highway W-Beam Galvanized Guardrail (Expressways / Major Bridges)
        if isExpressway {
            let railBotH: CGFloat = 0.46
            let railTopH: CGFloat = 0.78
            let railCol = isDark
                ? UIColor(red: 112/255, green: 128/255, blue: 150/255, alpha: 0.92)
                : UIColor(red: 204/255, green: 214/255, blue: 226/255, alpha: 0.96)
            let postCol = isDark
                ? UIColor(red: 64/255, green: 78/255, blue: 98/255, alpha: 0.95)
                : UIColor(red: 120/255, green: 134/255, blue: 150/255, alpha: 0.95)

            for side in [-1, 1] {
                let gxM = (side < 0) ? (roadLeftXM - 0.42) : (roadRightXM + 0.42)
                // Vertical steel posts every 8m
                let postPeriod: CGFloat = 8.0
                let pOff = worldScrollMeters.truncatingRemainder(dividingBy: postPeriod)
                var pz = postPeriod - pOff
                while pz < 95.0 {
                    if pz >= cam.nearZ && !inBranchGap(zM: pz, side: side) {
                        let fade = cam.distanceFade(atZ: pz, fadeStartZ: 56.0)
                        if fade > 0.06 {
                            let pBot = cam.project(xM: gxM, heightM: 0, zM: pz)
                            let pTop = cam.project(xM: gxM, heightM: railTopH + 0.06, zM: pz)
                            ctx.setStrokeColor(postCol.withAlphaComponent(fade).cgColor)
                            ctx.setLineWidth(max(1.2, cam.pxPerMeter(atZ: pz) * 0.11))
                            ctx.move(to: pBot); ctx.addLine(to: pTop); ctx.strokePath()
                        }
                    }
                    pz += postPeriod
                }
                // Horizontal W-beam strip
                let rSteps = 22
                for i in stride(from: rSteps - 1, through: 0, by: -1) {
                    let u0 = CGFloat(i) / CGFloat(rSteps)
                    let u1 = CGFloat(i + 1) / CGFloat(rSteps)
                    let z0 = cam.nearZ + (110.0 - cam.nearZ) * (u0 * u0)
                    let z1 = cam.nearZ + (110.0 - cam.nearZ) * (u1 * u1)
                    let zMid = (z0 + z1) * 0.5
                    if inBranchGap(zM: zMid, side: side) { continue }
                    let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 64.0)
                    guard fade > 0.05 else { continue }
                    let b0 = cam.project(xM: gxM, heightM: railBotH, zM: z0)
                    let b1 = cam.project(xM: gxM, heightM: railBotH, zM: z1)
                    let t1 = cam.project(xM: gxM, heightM: railTopH, zM: z1)
                    let t0 = cam.project(xM: gxM, heightM: railTopH, zM: z0)
                    ctx.setFillColor(railCol.withAlphaComponent(fade).cgColor)
                    ctx.beginPath()
                    ctx.move(to: b0); ctx.addLine(to: b1); ctx.addLine(to: t1); ctx.addLine(to: t0); ctx.closePath()
                    ctx.fillPath()
                }
            }
        } else {
            // 3. Minimalist 3D Translucent Extruded Urban City Buildings & Stylized Trees (back-to-front painter's order!)
            let blockPeriod: CGFloat = 24.0
            let bOff = worldScrollMeters.truncatingRemainder(dividingBy: blockPeriod)
            let baseIndex = Int(floor(worldScrollMeters / blockPeriod))

            // Draw back-to-front (`slot` from 5 down to 0) so foreground buildings naturally occlude distant ones!
            for slot in stride(from: 5, through: 0, by: -1) {
                let zNear = CGFloat(slot) * blockPeriod + (blockPeriod - bOff) - 6.0
                let zFar = zNear + 12.5
                guard zNear >= cam.nearZ + 2.0 && zNear <= 122.0 else { continue }
                let fade = cam.distanceFade(atZ: zNear, fadeStartZ: 64.0)
                guard fade > 0.06 else { continue }

                for side in [-1, 1] {
                    let midZ = (zNear + zFar) * 0.5
                    if inBranchGap(zM: midZ, side: side) { continue }
                    // Deterministic pseudo-random architectural variety per world block index
                    let worldId = baseIndex + slot + (side < 0 ? 17 : 53)
                    let hHash = abs((worldId * 37 + 13) % 100)
                    let heightM: CGFloat = 4.6 + CGFloat(hHash % 10) * 1.15
                    let setbackM: CGFloat = 5.4 + CGFloat((hHash / 10) % 3) * 0.9
                    let depthXM: CGFloat = 7.5 + CGFloat(hHash % 4) * 1.6

                    let innerX = (side < 0) ? (roadLeftXM - setbackM) : (roadRightXM + setbackM)
                    let outerX = (side < 0) ? (innerX - depthXM) : (innerX + depthXM)

                    // Skip if completely offscreen
                    let testPt = cam.project(xM: innerX, heightM: 0, zM: zNear)
                    if (side < 0 && testPt.x < -40) || (side > 0 && testPt.x > cam.width + 40) { continue }

                    // 3D Extruded Building Faces (Apple Maps / Huawei ADS clean low-contrast glass/concrete blocks)
                    let sideFaceCol = isDark
                        ? UIColor(red: 24/255, green: 35/255, blue: 54/255, alpha: 0.76 * fade)
                        : UIColor(red: 196/255, green: 207/255, blue: 221/255, alpha: 0.80 * fade)
                    let frontFaceCol = isDark
                        ? UIColor(red: 31/255, green: 45/255, blue: 68/255, alpha: 0.84 * fade)
                        : UIColor(red: 214/255, green: 224/255, blue: 236/255, alpha: 0.86 * fade)
                    let roofFaceCol = isDark
                        ? UIColor(red: 43/255, green: 60/255, blue: 88/255, alpha: 0.86 * fade)
                        : UIColor(red: 236/255, green: 242/255, blue: 249/255, alpha: 0.92 * fade)
                    let edgeStroke = isDark
                        ? UIColor(red: 71/255, green: 98/255, blue: 136/255, alpha: 0.35 * fade)
                        : UIColor.white.withAlphaComponent(0.55 * fade)

                    let pInB0 = cam.project(xM: innerX, heightM: 0, zM: zNear)
                    let pInB1 = cam.project(xM: innerX, heightM: 0, zM: zFar)
                    let pInT1 = cam.project(xM: innerX, heightM: heightM, zM: zFar)
                    let pInT0 = cam.project(xM: innerX, heightM: heightM, zM: zNear)
                    let pOutB0 = cam.project(xM: outerX, heightM: 0, zM: zNear)
                    let pOutT0 = cam.project(xM: outerX, heightM: heightM, zM: zNear)
                    let pOutT1 = cam.project(xM: outerX, heightM: heightM, zM: zFar)

                    // Inner street-facing wall
                    ctx.setFillColor(sideFaceCol.cgColor)
                    ctx.beginPath()
                    ctx.move(to: pInB0); ctx.addLine(to: pInB1); ctx.addLine(to: pInT1); ctx.addLine(to: pInT0); ctx.closePath()
                    ctx.fillPath()

                    // Front wall facing camera
                    ctx.setFillColor(frontFaceCol.cgColor)
                    ctx.beginPath()
                    ctx.move(to: pOutB0); ctx.addLine(to: pInB0); ctx.addLine(to: pInT0); ctx.addLine(to: pOutT0); ctx.closePath()
                    ctx.fillPath()

                    // Roof cap (visible when building is shorter or viewed from elevated chase-cam)
                    if pInT0.y > cam.horizonY - 2 {
                        ctx.setFillColor(roofFaceCol.cgColor)
                        ctx.beginPath()
                        ctx.move(to: pOutT0); ctx.addLine(to: pInT0); ctx.addLine(to: pInT1); ctx.addLine(to: pOutT1); ctx.closePath()
                        ctx.fillPath()
                    }

                    // Crisp 3D edge outline
                    ctx.setStrokeColor(edgeStroke.cgColor)
                    ctx.setLineWidth(0.75)
                    ctx.beginPath()
                    ctx.move(to: pInB0); ctx.addLine(to: pInT0); ctx.addLine(to: pInT1)
                    ctx.move(to: pInT0); ctx.addLine(to: pOutT0)
                    ctx.strokePath()

                    // Subtle glowing horizontal window strips at night
                    if isNightGlow && fade > 0.16 && heightM >= 6.0 {
                        let winCol = (hHash % 3 == 0)
                            ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.24 * fade)
                            : UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.20 * fade)
                        ctx.setStrokeColor(winCol.cgColor)
                        ctx.setLineWidth(max(1.0, cam.pxPerMeter(atZ: zNear) * 0.16))
                        let floors = min(4, Int(heightM / 2.6))
                        for f in 1...floors {
                            let fh = CGFloat(f) * 2.1
                            let w0 = cam.project(xM: innerX, heightM: fh, zM: zNear + 1.2)
                            let w1 = cam.project(xM: innerX, heightM: fh, zM: zFar - 1.2)
                            ctx.move(to: w0); ctx.addLine(to: w1)
                        }
                        ctx.strokePath()
                    }

                    // Sleek stylized 3D boulevard tree planted neatly between buildings on the verge
                    let treeZ = zNear - 4.2
                    if treeZ >= cam.nearZ + 2.5 && !inBranchGap(zM: treeZ, side: side) {
                        let skipForRoadName = (avoidSide == side && treeZ >= 7.5 && treeZ <= 24.0)
                        if !skipForRoadName {
                            let treeX = (side < 0) ? (roadLeftXM - 2.6) : (roadRightXM + 2.6)
                            let tBase = cam.project(xM: treeX, heightM: 0, zM: treeZ)
                            let tTop = cam.project(xM: treeX, heightM: 2.8, zM: treeZ)
                            let tPpm = cam.pxPerMeter(atZ: treeZ)
                            if tBase.x > -20 && tBase.x < cam.width + 20 && tPpm > 1.8 {
                                let tFade = cam.distanceFade(atZ: treeZ, fadeStartZ: 56.0)
                                // Ground shadow
                                ctx.setFillColor(UIColor.black.withAlphaComponent((isDark ? 0.26 : 0.14) * tFade).cgColor)
                                ctx.fillEllipse(in: CGRect(x: tBase.x - tPpm * 0.9, y: tBase.y - tPpm * 0.22, width: tPpm * 1.8, height: tPpm * 0.44))
                                // Trunk
                                ctx.setStrokeColor((isDark ? UIColor(red: 71/255, green: 62/255, blue: 56/255, alpha: 0.85 * tFade) : UIColor(red: 120/255, green: 102/255, blue: 88/255, alpha: 0.85 * tFade)).cgColor)
                                ctx.setLineWidth(max(1.2, tPpm * 0.16))
                                ctx.move(to: tBase); ctx.addLine(to: tTop); ctx.strokePath()
                                // Layered 3D foliage crown
                                let crownR = max(3.0, tPpm * 0.95)
                                let foliageDark = isDark
                                    ? UIColor(red: 16/255, green: 72/255, blue: 56/255, alpha: 0.88 * tFade)
                                    : UIColor(red: 74/255, green: 146/255, blue: 104/255, alpha: 0.88 * tFade)
                                let foliageLight = isDark
                                    ? UIColor(red: 24/255, green: 98/255, blue: 74/255, alpha: 0.85 * tFade)
                                    : UIColor(red: 112/255, green: 178/255, blue: 132/255, alpha: 0.86 * tFade)
                                ctx.setFillColor(foliageDark.cgColor)
                                ctx.fillEllipse(in: CGRect(x: tTop.x - crownR, y: tTop.y - crownR * 0.85, width: crownR * 2.0, height: crownR * 1.65))
                                ctx.setFillColor(foliageLight.cgColor)
                                ctx.fillEllipse(in: CGRect(x: tTop.x - crownR * 0.72, y: tTop.y - crownR * 1.15, width: crownR * 1.44, height: crownR * 1.25))
                            }
                        }
                    }
                }
            }
        }

        ctx.restoreGState()
    }
}
