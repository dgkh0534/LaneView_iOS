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
        /// -1 = left T-junction, +1 = right T-junction, 0 = full 4-way cross-street
        let side: Int
        let widthM: CGFloat
        let hasSignal: Bool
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
        var upcomingSignalDistM: CGFloat? = nil
        var upcomingSpeedLimitKmh: Int? = nil
        var upcomingSpeedLimitDistM: Int? = nil
        var upcomingBranches: [AdasSideBranch] = []
        var upcomingOverpassDistM: CGFloat? = nil
        var upcomingOverpassWidthM: CGFloat = 12.0
        var upcomingTunnelPortalDistM: CGFloat? = nil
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
        var lateralVelocity: CGFloat = 0.0
    }
    private var renderVehicles: [Int: RenderVehicle] = [:]
    /// Motorbike Cut-In Prediction state (-1 = left cut-in, +1 = right cut-in, 0 = none)
    private var cutInSide: Int = 0
    private var cutInFlashAlpha: CGFloat = 0.0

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
        self.isOpaque = true
        self.clearsContextBeforeDrawing = false
        self.layer.drawsAsynchronously = true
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
                ? CAFrameRateRange(minimum: 45, maximum: 60, preferred: 60)
                : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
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
        let isLowLightScene = isNightClock || (snap.aiCameraActive && snap.isNightVisionActive) || isHudMirrorMode || cachedOsmContext.isTunnel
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
        let fadeOutStep = CGFloat(dt * 1.05) // ~0.95s Kalman occlusion coasting under bridges/overpasses
        var toRemove: [Int] = []

        for (id, var rv) in renderVehicles {
            let prevLane = rv.displayLaneOffset
            let prevDepth = rv.displayDepth
            let prevAlpha = rv.alpha

            let nextLane = rv.displayLaneOffset + (rv.targetLaneOffset - rv.displayLaneOffset) * posLerp
            let instLatVel = (nextLane - rv.displayLaneOffset) / max(0.008, CGFloat(dt))
            rv.lateralVelocity = rv.lateralVelocity * 0.72 + instLatVel * 0.28
            rv.displayLaneOffset = nextLane
            rv.displayDepth += (rv.targetDepth - rv.displayDepth) * posLerp

            // Motorbike / Bicycle Cut-In Prediction (detects rapid inward swerve ~1.0-1.5s ahead!)
            if rv.isActive && (rv.vehicleType == .motorbike || rv.vehicleType == .bicycle) && rv.displayDepth < 0.44 {
                if rv.displayLaneOffset > 0.35 && rv.displayLaneOffset < 1.35 && rv.lateralVelocity < -0.52 {
                    cutInSide = 1
                    cutInFlashAlpha = 1.0
                } else if rv.displayLaneOffset < -0.35 && rv.displayLaneOffset > -1.35 && rv.lateralVelocity > 0.52 {
                    cutInSide = -1
                    cutInFlashAlpha = 1.0
                }
            }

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
        if cutInFlashAlpha > 0.01 {
            cutInFlashAlpha = max(0.0, cutInFlashAlpha - CGFloat(dt * 1.45))
            if cutInFlashAlpha <= 0.01 { cutInSide = 0 }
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

        // 2. Clean Studio xADAS Matte 3D Ground Plane Backdrop
        ctx.saveGState()
        let groundColors: [CGColor] = isHudMirrorMode
            ? [UIColor.black.cgColor, UIColor.black.cgColor]
            : (isDark
                ? [
                    UIColor(red: 28/255, green: 33/255, blue: 41/255, alpha: 1).cgColor,
                    UIColor(red: 24/255, green: 28/255, blue: 35/255, alpha: 1).cgColor,
                    UIColor(red: 19/255, green: 22/255, blue: 28/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 222/255, green: 229/255, blue: 238/255, alpha: 1).cgColor,
                    UIColor(red: 210/255, green: 218/255, blue: 228/255, alpha: 1).cgColor,
                    UIColor(red: 198/255, green: 208/255, blue: 220/255, alpha: 1).cgColor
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

        // Effective branching intersections (real OSM cross-streets/branches + active turn branch fallback)
        var activeBranches = osmCtx.upcomingBranches
        if activeBranches.isEmpty, snap.navTurnDirection != 0, let td = snap.navTurnDistanceMeters, td >= 12 && td <= 115 {
            activeBranches.append(AdasSideBranch(
                distM: CGFloat(td),
                side: snap.navTurnDirection < 0 ? -1 : 1,
                widthM: 9.0,
                hasSignal: osmCtx.hasTrafficSignalAhead
            ))
        }

        // Compute realistic 3D overhead gantries (Giá long môn 3D) at true world distances Z
        var activeGantryZs: [(zM: CGFloat, isCameraGantry: Bool)] = []
        if let camM = snap.nearbyCameraMeters, camM >= 9 && camM <= 132 {
            activeGantryZs.append((CGFloat(camM), true))
        }
        if snap.aiCameraActive && !snap.detectedGantryBoards.isEmpty {
            let aiGantryZ: CGFloat = activeBranches.first.map { max(14.0, $0.distM - 15.0) } ?? 32.0
            if !activeGantryZs.contains(where: { abs($0.zM - aiGantryZ) < 16.0 }) {
                activeGantryZs.append((aiGantryZ, false))
            }
        }
        if (osmCtx.isMajor || isExpressway || laneCount >= 3) && !osmCtx.isTunnel {
            if let firstBr = activeBranches.last(where: { $0.distM >= 25.0 && $0.distM <= 125.0 }) {
                let preJuncZ = firstBr.distM - 15.5
                if !activeGantryZs.contains(where: { abs($0.zM - preJuncZ) < 18.0 }) {
                    activeGantryZs.append((preJuncZ, false))
                }
            } else if isExpressway {
                let gantryPeriod: CGFloat = 140.0
                let gOff = worldScrollMeters.truncatingRemainder(dividingBy: gantryPeriod)
                var gz = (54.0 - gOff).truncatingRemainder(dividingBy: gantryPeriod)
                if gz < 10.0 { gz += gantryPeriod }
                if gz <= 122.0 && !activeGantryZs.contains(where: { abs($0.zM - gz) < 22.0 }) {
                    activeGantryZs.append((gz, false))
                }
            }
        }
        activeGantryZs.sort { $0.zM > $1.zM }

        // 3A. Distant Skyline Ridge (drawn BEFORE foreground 3D structures & horizon mist)
        if !isHudMirrorMode && !osmCtx.isTunnel {
            drawSkylineRidge(ctx: ctx, width: w, horizonY: horizonY, isLandscape: isLandscape, isNightGlow: isNightGlow)
        }

        // 3B. True 3D World Ground Grid, Sidewalks, Rounded 3D Intersections & Cross-Street Markings
        draw3DTerrainAndSideRoads(
            ctx: ctx,
            cam: cam,
            roadLeftXM: roadLeftEdgeXM,
            roadRightXM: roadRightEdgeXM,
            branches: activeBranches,
            overpassDistM: osmCtx.upcomingOverpassDistM,
            overpassWidthM: osmCtx.upcomingOverpassWidthM,
            isBridgeDeck: osmCtx.isBridge,
            isTunnel: osmCtx.isTunnel,
            isDark: isDark,
            isNightGlow: isNightGlow,
            isExpressway: isExpressway
        )

        // 3C. True 3D Asphalt Deck, Subtle Tire-Track Wear, Bridge Expansion Joints & Shoulder Shading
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
            isBridgeDeck: osmCtx.isBridge,
            isDark: isDark,
            isExpressway: isExpressway
        )

        // 4. xADAS Signature Solid Emerald Green Lead-Distance Trapezoid Carpet + Electric-Blue Target Lane Carpet!
        let visibleBottomTPreview = max(0.45, min(0.96, (visibleBottomY - horizonY) / roadSpanY))
        let egoTPreview: CGFloat = max(0.38, min(0.76, visibleBottomTPreview * (isLandscape ? 0.72 : 0.76)))
        let maxLeadTPreview: CGFloat = max(0.18, egoTPreview - (isLandscape ? 0.19 : 0.16))
        let minLeadTPreview: CGFloat = 0.08
        let leadCheck = snap.aiCameraActive ? snap.detectedVehicles.first(where: { $0.laneOffset == 0 }) : nil
        let safeCheckM = SafeDistanceCalc.minSafeDistanceM(for: speedKmh > 0 ? speedKmh : snap.speedLimitKmh) ?? 35
        let previewTooClose = (leadCheck != nil) && ((leadCheck?.estimatedMeters ?? 999) < safeCheckM) && (speedKmh >= 15)

        let egoFrontT = min(0.96, visibleBottomTPreview)
        let egoFrontZ = cam.zMeters(forT: egoFrontT)
        let leadStopZ: CGFloat
        if hasLeadLineT {
            let leadRearT = max(minLeadTPreview + 0.012, maxLeadTPreview - displayLeadLineT * (maxLeadTPreview - minLeadTPreview) + 0.015)
            leadStopZ = max(egoFrontZ + 3.5, min(96.0, cam.zMeters(forT: leadRearT)))
        } else {
            leadStopZ = 76.0
        }

        // Authentic xADAS Emerald Green (`#22C55E`) when safe, Amber (`#F59E0B`) when close, Red (`#EF4444`) on FCW!
        let glowBase: UIColor
        if isDanger || snap.fcwWarning {
            glowBase = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
        } else if previewTooClose || snap.leadVehicleBraking {
            glowBase = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        } else {
            glowBase = UIColor(red: 34/255, green: 197/255, blue: 94/255, alpha: 1)
        }
        draw3DEgoLaneCarpet(
            ctx: ctx,
            cam: cam,
            egoLaneIndex: egoLaneIndex,
            startZ: egoFrontZ,
            endZ: leadStopZ,
            hasLeadLock: hasLeadLineT,
            glowBase: glowBase,
            isDark: isDark
        )

        if snap.navTurnDirection != 0, let turnDist = snap.navTurnDistanceMeters, turnDist <= 280 {
            draw3DNavigationGuidance(
                ctx: ctx,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                laneCount: laneCount,
                egoLaneIndex: egoLaneIndex,
                direction: snap.navTurnDirection,
                turnDistM: CGFloat(turnDist),
                egoFrontZ: egoFrontZ,
                adjacentSafety: snap.adjacentLaneSafety,
                isMotorbike: isMotorbike,
                cam: cam,
                laneX: laneX
            )
        }

        // 5. 100% Uniform-Color Vietnam QCVN 41:2019 3D Lane Markings (Zero overlapping quads, exact junction/crosswalk clipping!)
        let beamMinT: CGFloat = displayHighBeamAlpha > 0.15 ? 0.08 : (displayLowBeamAlpha > 0.15 ? 0.40 : 1.1)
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
            crosswalkZ: effectiveCrosswalkZ,
            branches: activeBranches,
            ldwDirection: snap.aiCameraActive ? snap.ldwDirection : 0
        )

        // 5B. 100% Uniform-Color 3D Road Surface Markings (Turn Arrows, Speed Stencils, Zebra Crosswalks, Stop Bars & Diamonds)
        let resolvedTurnLanes = resolveTurnLanesForDisplay(
            laneCount: laneCount,
            osmTurnLanes: !snap.osmTurnLanes.isEmpty ? snap.osmTurnLanes : osmCtx.turnLanes,
            navTurnDirection: snap.navTurnDirection,
            navTurnDistM: snap.navTurnDistanceMeters
        )
        let paintedSurfaceZones = draw3DRoadSurfaceGuidance(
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
            branches: activeBranches,
            isRedLightOrStop: (snap.aiTrafficLightState == "Đỏ" || osmCtx.hasTrafficSignalAhead),
            navTurnDirection: snap.navTurnDirection,
            navTurnDistM: snap.navTurnDistanceMeters,
            isDark: isDark,
            isNightGlow: isNightGlow
        )

        // 5C. Subtle Forward Cruise / Radar Energy Chevrons (only when no solid lead-lock bar is active, skipping painted markings)
        let chevronMaxT = hasLeadLineT ? max(minLeadTPreview + 0.04, maxLeadTPreview - displayLeadLineT * (maxLeadTPreview - minLeadTPreview) + 0.04) : egoTPreview - 0.05
        let chevronColor: UIColor = UIColor.white
        let chevronStartT = max(0.16, egoTPreview - 0.09)
        let chevronEndT = max(0.08, min(chevronStartT - 0.08, hasLeadLineT ? (maxLeadTPreview - displayLeadLineT * (maxLeadTPreview - minLeadTPreview) + 0.04) : 0.14))
        if !hasLeadLineT && chevronStartT > chevronEndT + 0.05 && chevronMaxT > 0.08 {
            drawCruiseRadarChevrons(
                ctx: ctx,
                horizonY: horizonY,
                roadSpanY: roadSpanY,
                egoLaneIndex: egoLaneIndex,
                startT: chevronStartT,
                endT: chevronEndT,
                tint: chevronColor,
                laneX: laneX,
                cam: cam,
                excludedZonesZ: paintedSurfaceZones
            )
        }

        // 6B. True 3D Structures: Tunnel Interior / Tunnel Portal / Elevated Bridge Parapets / Crossing Overpass / Buildings
        if !isHudMirrorMode {
            if osmCtx.isTunnel {
                draw3DTunnelInterior(
                    ctx: ctx,
                    cam: cam,
                    roadLeftXM: roadLeftEdgeXM,
                    roadRightXM: roadRightEdgeXM,
                    isDark: isDark
                )
            } else {
                draw3DRoadsideArchitecture(
                    ctx: ctx,
                    cam: cam,
                    roadLeftXM: roadLeftEdgeXM,
                    roadRightXM: roadRightEdgeXM,
                    branches: activeBranches,
                    tunnelPortalZ: osmCtx.upcomingTunnelPortalDistM,
                    isBridgeDeck: osmCtx.isBridge,
                    isDark: isDark,
                    isNightGlow: isNightGlow,
                    isExpressway: isExpressway,
                    avoidSide: avoidLightSide
                )
                if let portalZ = osmCtx.upcomingTunnelPortalDistM, portalZ >= 6.5 && portalZ <= 125.0 {
                    draw3DTunnelPortalStructure(
                        ctx: ctx,
                        cam: cam,
                        portalZ: portalZ,
                        roadLeftXM: roadLeftEdgeXM,
                        roadRightXM: roadRightEdgeXM,
                        roadName: rawRoadName,
                        isDark: isDark
                    )
                }
                if let overpassZ = osmCtx.upcomingOverpassDistM, overpassZ >= 7.5 && overpassZ <= 130.0 {
                    draw3DCrossingOverpassStructure(
                        ctx: ctx,
                        cam: cam,
                        overpassZ: overpassZ,
                        deckWidthM: osmCtx.upcomingOverpassWidthM,
                        roadLeftXM: roadLeftEdgeXM,
                        roadRightXM: roadRightEdgeXM,
                        isDark: isDark
                    )
                }
            }
        }

        // 6C. Scrolling 3D Perspective Roadside Reflective Guide Posts / Bollards (outer shoulders when not in tunnel/bridge)
        let bollardCount = 8
        if !osmCtx.isTunnel && !osmCtx.isBridge {
            ctx.saveGState()
            for sideSlot in [leftOuterEdgeSlot - 0.10, rightOuterEdgeSlot + 0.10] {
                let isRightSide = sideSlot > 0
                for i in 0..<bollardCount {
                    let raw = (CGFloat(i) + scrollPhase) / CGFloat(bollardCount)
                    let t = raw * raw
                    if t <= 0.05 || t >= 0.99 { continue }
                    let bz = cam.zMeters(forT: t)
                    let inBranchGap = activeBranches.contains { br in
                        (br.side == 0 || ((br.side > 0) == isRightSide)) && abs(bz - br.distM) < (br.widthM * 0.72)
                    }
                    if inBranchGap { continue }
                    if let pz = osmCtx.upcomingTunnelPortalDistM, bz >= pz - 2.0 { continue }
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
        }

        // 6D. Scrolling Highway Streetlights with warm amber asphalt light pools (Night/Dark mode, outside tunnels)
        if isNightGlow && !isHudMirrorMode && !osmCtx.isTunnel {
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
        if !osmCtx.isTunnel {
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
        }

        // 7A. 3D Sidewalk Roadside Street Name (strictly outside outer curb — 100% guaranteed NEVER to overlap any lane!)
        if !rawRoadName.isEmpty && !osmCtx.isTunnel {
            draw3DRoadsideStreetName(
                ctx: ctx,
                cam: cam,
                rawRoadName: rawRoadName,
                roadLeftXM: roadLeftEdgeXM,
                roadRightXM: roadRightEdgeXM,
                preferRightSide: roadNameRightShoulder,
                branches: activeBranches,
                isDark: isDark
            )
        }

        // 7B. Erected 3D Standing Cantilever Traffic Light Poles (`Cây đèn đỏ dựng 3D`) + 3D Space-Truss Overhead Gantries
        if !osmCtx.isTunnel && !isHudMirrorMode {
            var signalPoleZs: [CGFloat] = []
            for br in activeBranches where br.hasSignal {
                let sz = br.distM - br.widthM * 0.5 - 1.4
                if sz >= 7.5 && sz <= 108.0 { signalPoleZs.append(sz) }
            }
            if signalPoleZs.isEmpty {
                if let sigZ = osmCtx.upcomingSignalDistM, sigZ >= 7.5 && sigZ <= 108.0 {
                    signalPoleZs.append(sigZ)
                } else if snap.aiCameraActive && snap.aiTrafficLightState != nil {
                    signalPoleZs.append(effectiveCrosswalkZ ?? 32.0)
                }
            }
            for sz in signalPoleZs.sorted(by: >) {
                draw3DStandingTrafficLightPoles(
                    ctx: ctx,
                    cam: cam,
                    signalZ: sz,
                    roadLeftXM: roadLeftEdgeXM,
                    roadRightXM: roadRightEdgeXM,
                    laneCount: laneCount,
                    isOneWay: osmCtx.isOneWay,
                    activeState: snap.aiTrafficLightState,
                    isNightGlow: isNightGlow,
                    isDark: isDark
                )
            }

            for gItem in activeGantryZs {
                drawRealistic3DGantry(
                    ctx: ctx,
                    cam: cam,
                    gantryZ: gItem.zM,
                    roadLeftXM: roadLeftEdgeXM,
                    roadRightXM: roadRightEdgeXM,
                    laneCount: laneCount,
                    turnLanes: resolvedTurnLanes,
                    speedLimitKmh: snap.speedLimitKmh,
                    roadName: rawRoadName,
                    detectedBoards: snap.aiCameraActive ? snap.detectedGantryBoards : [],
                    isExpressway: isExpressway,
                    hasEnforcementCameras: gItem.isCameraGantry,
                    isRedLightCam: snap.nearbyCameraIsRedLight,
                    isDark: isDark
                )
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
                // Magnetic 3D Lane-Lock: gently snap vehicles onto exact 3D lane centerlines so they track curved lanes cleanly
                let nearestDiscrete = round(rawContinuousLane)
                let distToCenter = abs(rawContinuousLane - nearestDiscrete)
                let stabilizedLane = (distToCenter < 0.36)
                    ? (nearestDiscrete + (rawContinuousLane - nearestDiscrete) * 0.22)
                    : rawContinuousLane
                let clampedLane = max(0.0, min(CGFloat(laneCount - 1), stabilizedLane))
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
        // Pure First-Person xADAS Cockpit Mode (no ego car icon obstructing the foreground emerald carpet!)
        _ = (egoStyle, egoRect)

        // 10B. 3D Overhead Traffic Light Housing (when AI detects red/yellow/green signal; 3D Gantries render in true 3D space at 7B!)
        let hasGantryBoards = snap.aiCameraActive && !snap.detectedGantryBoards.isEmpty
        let hasGantry = !activeGantryZs.isEmpty || (snap.aiCameraActive && (snap.aiTrafficLightState != nil || hasGantryBoards))
        if hasGantryBoards && isHudMirrorMode {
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
            } else if !isHudMirrorMode && leadSkyInfo == nil {
                drawXAdasAssistHeader(
                    ctx: ctx,
                    centerX: centerX,
                    topY: max(topInset + 6, min(horizonY - 34, topInset + 10)),
                    snap: snap
                )
            }
        } else if !isHudMirrorMode && leadSkyInfo == nil {
            drawXAdasAssistHeader(
                ctx: ctx,
                centerX: centerX,
                topY: max(topInset + 6, min(horizonY - 34, topInset + 10)),
                snap: snap
            )
        }

        if !isHudMirrorMode {
            drawV42SmartOverlays(ctx: ctx, width: w, height: h, topInset: topInset, snap: snap)
        }

        // 11B. xADAS Upcoming QCVN Speed Limit / Camera Preview Badge on Right Margin (`60` + `50m` orange distance tag!)
        if !isHudMirrorMode {
            let previewSpd = osmCtx.upcomingSpeedLimitKmh ?? snap.upcomingSpeedLimitKmh
            let previewDist = osmCtx.upcomingSpeedLimitDistM ?? snap.upcomingSpeedLimitDistM ?? snap.nearbyCameraMeters
            if let dM = previewDist, dM >= 15 && dM <= 350 {
                let dispSpeed = previewSpd ?? snap.speedLimitKmh
                let badgeX = w - (isLandscape ? 42 : 34)
                let badgeY = max(topInset + 148, horizonY + 18)
                drawXAdasUpcomingQcvnPreview(
                    ctx: ctx,
                    center: CGPoint(x: badgeX, y: badgeY),
                    speedLimit: dispSpeed,
                    distanceMeters: dM,
                    isCamera: (previewSpd == nil && snap.nearbyCameraMeters != nil)
                )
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
    /// (strictly skips any Z band occupied by painted surface arrows, speed stencils, or crosswalks so markings NEVER overlap!)
    private func drawCruiseRadarChevrons(
        ctx: CGContext,
        horizonY: CGFloat,
        roadSpanY: CGFloat,
        egoLaneIndex: Int,
        startT: CGFloat,
        endT: CGFloat,
        tint: UIColor,
        laneX: (CGFloat, CGFloat) -> CGFloat,
        cam: Adas3DCamera? = nil,
        excludedZonesZ: [(CGFloat, CGFloat)] = []
    ) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let span = max(0.05, startT - endT)
        let count = 3
        for i in 0..<count {
            let progress = (cruiseWavePhase + CGFloat(i) / CGFloat(count)).truncatingRemainder(dividingBy: 1.0)
            let t = startT - progress * span
            if let c = cam {
                let cz = c.zMeters(forT: t)
                if excludedZonesZ.contains(where: { cz >= $0.0 && cz <= $0.1 }) {
                    continue
                }
            }
            let tipT = max(0.04, t - 0.030 * (0.5 + t * 0.7))
            let yBase = horizonY + roadSpanY * t
            let yTip = horizonY + roadSpanY * tipT
            let leftX = laneX(CGFloat(egoLaneIndex) + 0.28, t)
            let rightX = laneX(CGFloat(egoLaneIndex + 1) - 0.28, t)
            let midX = laneX(CGFloat(egoLaneIndex) + 0.50, tipT)

            let fadeIn = min(1.0, progress / 0.20)
            let fadeOut = min(1.0, (1.0 - progress) / 0.30)
            let alpha = 0.22 * fadeIn * fadeOut
            guard alpha > 0.02 else { continue }

            ctx.setStrokeColor(tint.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(max(1.3, 1.1 + t * 2.0))
            ctx.move(to: CGPoint(x: leftX, y: yBase))
            ctx.addLine(to: CGPoint(x: midX, y: yTip))
            ctx.addLine(to: CGPoint(x: rightX, y: yBase))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// xADAS Electric-Blue Target Turn / Lane-Change Carpet + Rounded Light-Blue 3D Target Landing Box + UN R79 Safety Check!
    private func draw3DNavigationGuidance(
        ctx: CGContext,
        horizonY: CGFloat,
        roadSpanY: CGFloat,
        laneCount: Int,
        egoLaneIndex: Int,
        direction: Int,
        turnDistM: CGFloat = 60.0,
        egoFrontZ: CGFloat = 7.5,
        adjacentSafety: AdjacentLaneSafetyInfo = AdjacentLaneSafetyInfo(),
        isMotorbike: Bool = false,
        cam: Adas3DCamera? = nil,
        laneX: (CGFloat, CGFloat) -> CGFloat
    ) {
        let targetLane = direction < 0 ? 0 : (laneCount - 1)
        let isSideSafe = direction < 0 ? adjacentSafety.leftLaneSafe : adjacentSafety.rightLaneSafe
        let sideClosestM = direction < 0 ? adjacentSafety.leftClosestMeters : adjacentSafety.rightClosestMeters

        let laneFillColor: UIColor
        let slotFillColor: UIColor
        if !isSideSafe {
            laneFillColor = UIColor(red: 234/255, green: 88/255, blue: 12/255, alpha: 0.78)
            slotFillColor = UIColor(red: 251/255, green: 146/255, blue: 60/255, alpha: 0.82)
        } else if isMotorbike {
            laneFillColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 0.80)
            slotFillColor = UIColor(red: 125/255, green: 211/255, blue: 252/255, alpha: 0.82)
        } else {
            // Exact xADAS / qmpilot Electric Blue target lane carpet (`#0E8CEB`) + Sky-Blue landing slot (`#8AD4FF`)
            laneFillColor = UIColor(red: 14/255, green: 140/255, blue: 235/255, alpha: 0.82)
            slotFillColor = UIColor(red: 138/255, green: 212/255, blue: 255/255, alpha: 0.82)
        }

        ctx.saveGState()

        if let c = cam {
            let maxZ = min(116.0, max(36.0, turnDistM + 4.0))
            let tLeftXM = c.laneSlotXMeters(CGFloat(targetLane)) + 0.18
            let tRightXM = c.laneSlotXMeters(CGFloat(targetLane + 1)) - 0.18
            let tCenterXM = c.laneSlotXMeters(CGFloat(targetLane) + 0.5)

            // 1. Vibrant xADAS Electric-Blue Full Target Lane Carpet
            let blueLanePath = build3DRibbonPath(cam: c, leftXM: tLeftXM, rightXM: tRightXM, zStart: c.nearZ, zEnd: maxZ, steps: 24)
            ctx.saveGState()
            ctx.addPath(blueLanePath.cgPath)
            ctx.clip()
            let blueCols: [CGColor] = [
                laneFillColor.withAlphaComponent(0.32).cgColor,
                laneFillColor.withAlphaComponent(0.76).cgColor,
                laneFillColor.withAlphaComponent(0.88).cgColor
            ]
            if let bg = CGGradient(colorsSpace: rgbColorSpace, colors: blueCols as CFArray, locations: [0.0, 0.35, 1.0]) {
                ctx.drawLinearGradient(bg, start: CGPoint(x: c.centerX, y: c.horizonY), end: CGPoint(x: c.centerX, y: c.height), options: [])
            }
            ctx.restoreGState()

            // 2. Crisp Pure-White Center Trajectory Spine inside the Blue Target Lane (exact xADAS look!)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.beginPath()
            let spineSteps = 20
            let spineStartZ = max(c.nearZ + 6.5, egoFrontZ + 4.6)
            if maxZ > spineStartZ + 2.0 {
                for s in 0...spineSteps {
                    let u = CGFloat(s) / CGFloat(spineSteps)
                    let z = spineStartZ + (maxZ - spineStartZ) * (u * u)
                    let pt = c.project(xM: tCenterXM, zM: z)
                    if s == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                }
                ctx.strokePath()
            }

            // 3. Signature xADAS 3D Rounded Light-Sky-Blue Target Car Landing Slot Box (`[   ]` with crisp white border!)
            if targetLane != egoLaneIndex {
                let boxNearZ = max(c.nearZ + 0.5, egoFrontZ - 1.2)
                let boxFarZ = boxNearZ + 5.0
                let boxLeftXM = tLeftXM + 0.16
                let boxRightXM = tRightXM - 0.16

                let pBL = c.project(xM: boxLeftXM, zM: boxNearZ)
                let pBR = c.project(xM: boxRightXM, zM: boxNearZ)
                let pTR = c.project(xM: boxRightXM, zM: boxFarZ)
                let pTL = c.project(xM: boxLeftXM, zM: boxFarZ)

                // Smooth rounded-corner perspective quad
                let slotPath = UIBezierPath()
                func lerpPt(_ a: CGPoint, _ b: CGPoint, _ f: CGFloat) -> CGPoint {
                    CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                }
                let cf: CGFloat = 0.14
                slotPath.move(to: lerpPt(pBL, pBR, cf))
                slotPath.addLine(to: lerpPt(pBR, pBL, cf))
                slotPath.addQuadCurve(to: lerpPt(pBR, pTR, cf), controlPoint: pBR)
                slotPath.addLine(to: lerpPt(pTR, pBR, cf))
                slotPath.addQuadCurve(to: lerpPt(pTR, pTL, cf), controlPoint: pTR)
                slotPath.addLine(to: lerpPt(pTL, pTR, cf))
                slotPath.addQuadCurve(to: lerpPt(pTL, pBL, cf), controlPoint: pTL)
                slotPath.addLine(to: lerpPt(pBL, pTL, cf))
                slotPath.addQuadCurve(to: lerpPt(pBL, pBR, cf), controlPoint: pBL)
                slotPath.close()

                ctx.setFillColor(slotFillColor.cgColor)
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.96).cgColor)
                ctx.setLineWidth(2.2)
                ctx.addPath(slotPath.cgPath)
                ctx.drawPath(using: .fillStroke)

                // UN R79 §5.6.4.7 Safety Gap Warning Label if an adjacent vehicle is too close!
                if !isSideSafe, let adjM = sideClosestM {
                    let midSlot = c.project(xM: tCenterXM, heightM: 0.35, zM: (boxNearZ + boxFarZ) * 0.5)
                    let warnTxt = "\(adjM)m • cần \(adjacentSafety.requiredSafeGapMeters)m" as NSString
                    let wf = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .heavy)
                    let wa: [NSAttributedString.Key: Any] = [.font: wf, .foregroundColor: UIColor.white]
                    let wsz = warnTxt.size(withAttributes: wa)
                    let wRect = CGRect(x: midSlot.x - wsz.width * 0.5 - 7, y: midSlot.y - wsz.height * 0.5 - 3, width: wsz.width + 14, height: wsz.height + 6)
                    ctx.setFillColor(UIColor(red: 185/255, green: 28/255, blue: 28/255, alpha: 0.95).cgColor)
                    ctx.addPath(UIBezierPath(roundedRect: wRect, cornerRadius: wRect.height * 0.5).cgPath)
                    ctx.fillPath()
                    warnTxt.draw(at: CGPoint(x: wRect.minX + 7, y: wRect.minY + 3), withAttributes: wa)
                }
            }
        } else if targetLane != egoLaneIndex {
            let ribbonSteps = 16
            let path = UIBezierPath()
            path.move(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.12, 0.05), y: horizonY + roadSpanY * 0.05))
            for s in 0...ribbonSteps {
                let t = 0.05 + 0.85 * (CGFloat(s) / CGFloat(ribbonSteps))
                path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane + 1) - 0.12, t), y: horizonY + roadSpanY * t))
            }
            for s in stride(from: ribbonSteps, through: 0, by: -1) {
                let t = 0.05 + 0.85 * (CGFloat(s) / CGFloat(ribbonSteps))
                path.addLine(to: CGPoint(x: laneX(CGFloat(targetLane) + 0.12, t), y: horizonY + roadSpanY * t))
            }
            path.close()
            ctx.setFillColor(laneFillColor.withAlphaComponent(0.65).cgColor)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }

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

    // MARK: - Live OSM 3D Road Context Extractor (Curvature, 4-Way Intersections, Overpasses & Tunnels)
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

        // 1. Match active road segment closest to vehicle (including bridges AND tunnels!)
        let hasCourse = (course >= 0 && (snap.speedKmh ?? 0) >= 3)
        var bestRoad: OsmRoadGeometry? = nil
        var bestSegIdx: Int = 0
        var bestSegT: Double = 0
        var bestReversed: Bool = false
        var bestScore: Double = Double.greatestFiniteMagnitude

        for road in snap.osmRoadGeometries where road.coordinates.count >= 2 {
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
                if d > 38.0 { continue }

                let segB = bearingDeg(from: a, to: b)
                let diffFwd = abs(signedAngleDelta(from: course, to: segB))
                let diffRev = abs(signedAngleDelta(from: course, to: (segB + 180.0).truncatingRemainder(dividingBy: 360.0)))
                let useRev = (!road.isOneWay && hasCourse && diffRev < diffFwd)
                let minHeadingDiff = hasCourse ? (useRev ? diffRev : diffFwd) : 0.0
                if hasCourse && minHeadingDiff > 55.0 { continue }
                let score = d + minHeadingDiff * 0.24 - (road.isMajor ? 3.2 : 0.0)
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
        let currentLayer: Int
        if let road = bestRoad {
            ctxOut.isOneWay = road.isOneWay
            ctxOut.isMajor = road.isMajor
            ctxOut.isBridge = road.isBridge || road.layer > 0
            ctxOut.isTunnel = road.isTunnel || road.layer < 0
            ctxOut.highwayType = road.highwayType
            ctxOut.turnLanes = !road.turnLanes.isEmpty ? road.turnLanes : snap.osmTurnLanes
            ctxOut.opposingLaneCount = road.isOneWay ? 0 : max(1, min(2, max(1, road.lanes / 2)))
            currentLayer = road.layer

            let a = road.coordinates[bestSegIdx]
            let b = road.coordinates[bestSegIdx + 1]
            let segB = bearingDeg(from: a, to: b)
            effectiveCourse = hasCourse ? course : (bestReversed ? (segB + 180.0).truncatingRemainder(dividingBy: 360.0) : segB)

            var walked: Double = 0
            var lookCoord = OsmCoord(
                latitude: a.latitude + bestSegT * (b.latitude - a.latitude),
                longitude: a.longitude + bestSegT * (b.longitude - a.longitude)
            )
            var midAheadCoord = lookCoord
            var farAheadCoord = lookCoord
            let targetWalkM = 76.0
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
                    if walked <= 38.0 { midAheadCoord = next }
                    farAheadCoord = next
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
                    if walked <= 38.0 { midAheadCoord = next }
                    farAheadCoord = next
                    idx -= 1
                }
            }
            if walked >= 14.0 {
                let startC = OsmCoord(latitude: userCoord.latitude, longitude: userCoord.longitude)
                let midB = bearingDeg(from: startC, to: midAheadCoord)
                let farB = bearingDeg(from: startC, to: farAheadCoord)
                let dMid = signedAngleDelta(from: effectiveCourse, to: midB)
                let dFar = signedAngleDelta(from: effectiveCourse, to: farB)
                let blendedDeg = dMid * 0.58 + dFar * 0.42
                ctxOut.osmCurvature = CGFloat(max(-1.0, min(1.0, blendedDeg / 32.0)))
            }
        } else {
            effectiveCourse = course >= 0 ? course : 0
            currentLayer = 0
            ctxOut.turnLanes = snap.osmTurnLanes
            ctxOut.isOneWay = (snap.speedLimitKmh >= 80)
            ctxOut.opposingLaneCount = ctxOut.isOneWay ? 0 : 1
        }

        // 2. Scan upcoming OSM zebra crosswalks & traffic signals within 8..115m ahead
        let forwardRad = effectiveCourse * .pi / 180.0
        let fwdX = sin(forwardRad)
        let fwdY = cos(forwardRad)
        let rightX = cos(forwardRad)
        let rightY = -sin(forwardRad)

        var nearestCw: CGFloat? = nil
        var hasSignal = false
        var signalDistances: [CGFloat] = []
        for f in snap.osmSuperMapFeatures {
            let rx = (f.longitude - userCoord.longitude) * 111320.0 * cosLat
            let ry = (f.latitude - userCoord.latitude) * 111320.0
            let alongM = rx * fwdX + ry * fwdY
            let lateralM = rx * rightX + ry * rightY
            guard alongM >= 8.0 && alongM <= 118.0 && abs(lateralM) <= 22.0 else { continue }
            let dCG = CGFloat(alongM)
            if nearestCw == nil || dCG < nearestCw! {
                nearestCw = dCG
            }
            if f.kind == .trafficSignal {
                hasSignal = true
                signalDistances.append(dCG)
            }
        }
        ctxOut.upcomingCrosswalkDistM = nearestCw
        ctxOut.hasTrafficSignalAhead = hasSignal
        ctxOut.upcomingSignalDistM = signalDistances.min()

        // Scan upcoming speed limit transitions within 20..240m ahead along aligned OSM road segments
        var bestUpcomingSpd: (spd: Int, distM: Int)? = nil
        for road in snap.osmRoadGeometries where road.id != (bestRoad?.id ?? -1) {
            guard let ms = road.maxspeedKmh, ms != snap.speedLimitKmh, road.coordinates.count >= 2 else { continue }
            let c0 = road.coordinates[0]
            let rx = (c0.longitude - userCoord.longitude) * 111320.0 * cosLat
            let ry = (c0.latitude - userCoord.latitude) * 111320.0
            let alongM = rx * fwdX + ry * fwdY
            let lateralM = rx * rightX + ry * rightY
            guard alongM >= 20.0 && alongM <= 240.0 && abs(lateralM) <= 18.0 else { continue }
            let segB = bearingDeg(from: c0, to: road.coordinates[1])
            if abs(signedAngleDelta(from: effectiveCourse, to: segB)) <= 34.0 {
                let dInt = Int(alongM.rounded())
                if bestUpcomingSpd == nil || dInt < bestUpcomingSpd!.distM {
                    bestUpcomingSpd = (ms, dInt)
                }
            }
        }
        ctxOut.upcomingSpeedLimitKmh = bestUpcomingSpd?.spd
        ctxOut.upcomingSpeedLimitDistM = bestUpcomingSpd?.distM

        // 3. Detect real OSM 3-way / 4-way Intersections, Crossing Overpasses & Upcoming Tunnel Portals!
        let activeId = bestRoad?.id ?? -1
        var rawBranches: [(distM: CGFloat, side: Int, widthM: CGFloat)] = []
        var nearestOverpassM: CGFloat? = nil
        var nearestOverpassW: CGFloat = 12.0
        var nearestTunnelPortalM: CGFloat? = nil

        for road in snap.osmRoadGeometries where road.id != activeId && road.coordinates.count >= 2 {
            let roadIsElevated = road.isBridge || road.layer > currentLayer
            let roadIsTunnel = road.isTunnel || road.layer < 0

            // A. Upcoming Tunnel / Underpass Portal directly ahead on our trajectory
            if !ctxOut.isTunnel && roadIsTunnel {
                for endIdx in [0, road.coordinates.count - 1] {
                    let c = road.coordinates[endIdx]
                    let rx = (c.longitude - userCoord.longitude) * 111320.0 * cosLat
                    let ry = (c.latitude - userCoord.latitude) * 111320.0
                    let alongM = rx * fwdX + ry * fwdY
                    let lateralM = rx * rightX + ry * rightY
                    guard alongM >= 7.5 && alongM <= 125.0 && abs(lateralM) <= 12.0 else { continue }
                    let nxt = road.coordinates[endIdx == 0 ? 1 : (road.coordinates.count - 2)]
                    let b = bearingDeg(from: c, to: nxt)
                    if abs(signedAngleDelta(from: effectiveCourse, to: b)) <= 32.0 {
                        let dCG = CGFloat(alongM)
                        if nearestTunnelPortalM == nil || dCG < nearestTunnelPortalM! {
                            nearestTunnelPortalM = dCG
                        }
                    }
                }
                continue
            }

            // B. Crossing Elevated Overpass / Flyover above our road (`roadIsElevated` while we are below it!)
            if !ctxOut.isBridge && roadIsElevated {
                for i in 0..<(road.coordinates.count - 1) {
                    let a = road.coordinates[i]
                    let b = road.coordinates[i + 1]
                    let ax = (a.longitude - userCoord.longitude) * 111320.0 * cosLat
                    let ay = (a.latitude - userCoord.latitude) * 111320.0
                    let bx = (b.longitude - userCoord.longitude) * 111320.0 * cosLat
                    let by = (b.latitude - userCoord.latitude) * 111320.0
                    let latA = ax * rightX + ay * rightY
                    let latB = bx * rightX + by * rightY
                    // Segment crosses our forward centerline (`latA` and `latB` on opposite sides or very close)
                    if (latA * latB <= 0.0) || min(abs(latA), abs(latB)) <= 7.0 {
                        let denom = abs(latA - latB)
                        let frac = denom > 0.01 ? max(0.0, min(1.0, abs(latA) / denom)) : 0.5
                        let crossAlongM = (ax + frac * (bx - ax)) * fwdX + (ay + frac * (by - ay)) * fwdY
                        guard crossAlongM >= 8.0 && crossAlongM <= 130.0 else { continue }
                        let segB = bearingDeg(from: a, to: b)
                        let crossAng = abs(signedAngleDelta(from: effectiveCourse, to: segB))
                        if crossAng >= 32.0 && crossAng <= 148.0 {
                            let dCG = CGFloat(crossAlongM)
                            let wCG = CGFloat(max(8.5, min(18.0, Double(max(2, road.lanes)) * 3.4)))
                            if nearestOverpassM == nil || dCG < nearestOverpassM! {
                                nearestOverpassM = dCG
                                nearestOverpassW = wCG
                            }
                        }
                    }
                }
                continue
            }

            // C. Same-grade Cross-Streets & Side-Road Branches (check all vertices & crossing segments!)
            guard road.layer == currentLayer && !roadIsTunnel else { continue }
            let roadW = CGFloat(max(6.2, min(14.0, Double(max(1, road.lanes)) * 3.2)))

            // Check if this road crosses straight across our path (4-way intersection!)
            var foundCross = false
            for i in 0..<(road.coordinates.count - 1) {
                let a = road.coordinates[i]
                let b = road.coordinates[i + 1]
                let ax = (a.longitude - userCoord.longitude) * 111320.0 * cosLat
                let ay = (a.latitude - userCoord.latitude) * 111320.0
                let bx = (b.longitude - userCoord.longitude) * 111320.0 * cosLat
                let by = (b.latitude - userCoord.latitude) * 111320.0
                let latA = ax * rightX + ay * rightY
                let latB = bx * rightX + by * rightY
                if latA * latB < -4.0 {
                    let frac = abs(latA) / max(0.1, abs(latA - latB))
                    let alongM = (ax + frac * (bx - ax)) * fwdX + (ay + frac * (by - ay)) * fwdY
                    if alongM >= 10.0 && alongM <= 118.0 {
                        let segB = bearingDeg(from: a, to: b)
                        let ang = abs(signedAngleDelta(from: effectiveCourse, to: segB))
                        if ang >= 38.0 && ang <= 142.0 {
                            rawBranches.append((CGFloat(alongM), 0, roadW))
                            foundCross = true
                            break
                        }
                    }
                }
            }
            if foundCross { continue }

            // Otherwise check T-junction / Y-branch endpoints joining our corridor
            for endIdx in [0, road.coordinates.count - 1] {
                let c = road.coordinates[endIdx]
                let rx = (c.longitude - userCoord.longitude) * 111320.0 * cosLat
                let ry = (c.latitude - userCoord.latitude) * 111320.0
                let alongM = rx * fwdX + ry * fwdY
                let lateralM = rx * rightX + ry * rightY
                guard alongM >= 11.0 && alongM <= 118.0 && abs(lateralM) <= 15.0 else { continue }
                let other = road.coordinates[endIdx == 0 ? 1 : (road.coordinates.count - 2)]
                let outBearing = bearingDeg(from: c, to: other)
                let delta = signedAngleDelta(from: effectiveCourse, to: outBearing)
                if delta >= -142.0 && delta <= -32.0 {
                    rawBranches.append((CGFloat(alongM), -1, roadW))
                } else if delta >= 32.0 && delta <= 142.0 {
                    rawBranches.append((CGFloat(alongM), 1, roadW))
                }
            }
        }

        // Merge opposing left + right branches at the same distance (within 16m) into a unified 4-way intersection (`side = 0`)
        var mergedBranches: [AdasSideBranch] = []
        for item in rawBranches.sorted(by: { $0.distM < $1.distM }) {
            let sigHere = signalDistances.contains { abs($0 - item.distM) <= 22.0 }
            if let idx = mergedBranches.firstIndex(where: { abs($0.distM - item.distM) < 16.0 }) {
                let prev = mergedBranches[idx]
                let combinedSide = (prev.side != item.side) ? 0 : prev.side
                mergedBranches[idx] = AdasSideBranch(
                    distM: (prev.distM + item.distM) * 0.5,
                    side: combinedSide,
                    widthM: max(prev.widthM, item.widthM),
                    hasSignal: prev.hasSignal || sigHere
                )
            } else if mergedBranches.count < 4 {
                mergedBranches.append(AdasSideBranch(distM: item.distM, side: item.side, widthM: item.widthM, hasSignal: sigHere))
            }
        }

        ctxOut.upcomingBranches = mergedBranches.sorted { $0.distM > $1.distM }
        ctxOut.upcomingOverpassDistM = nearestOverpassM
        ctxOut.upcomingOverpassWidthM = nearestOverpassW
        ctxOut.upcomingTunnelPortalDistM = nearestTunnelPortalM
        cachedOsmContext = ctxOut
    }

    // MARK: - Unified Paint Palette & True 3D World Helpers
    private func unifiedTrafficWhite(isDark: Bool) -> UIColor {
        isDark
            ? UIColor(red: 246/255, green: 249/255, blue: 254/255, alpha: 0.96)
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.98)
    }

    private func unifiedTrafficYellow() -> UIColor {
        UIColor(red: 250/255, green: 196/255, blue: 28/255, alpha: 0.97)
    }

    /// Uniform paint visibility: 100% consistent color & brightness up to 94m ahead (zero faint/bright patchwork!),
    /// smoothly dissolving only in the distant horizon mist (94m..148m).
    @inline(__always)
    private func uniformPaintFade(cam: Adas3DCamera, atZ zM: CGFloat) -> CGFloat {
        if zM <= 94.0 { return 1.0 }
        return max(0.0, min(1.0, 1.0 - (zM - 94.0) / max(10.0, cam.farZ - 94.0)))
    }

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
        let z1 = max(z0 + 0.35, max(zStart, zEnd))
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

    // MARK: - 3D Terrain, Sidewalks & Lifelike 3D Intersections (Ngã ba / Ngã tư 3D chuẩn chi tiết)
    private func draw3DTerrainAndSideRoads(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        branches: [AdasSideBranch],
        overpassDistM: CGFloat?,
        overpassWidthM: CGFloat,
        isBridgeDeck: Bool,
        isTunnel: Bool,
        isDark: Bool,
        isNightGlow: Bool,
        isExpressway: Bool
    ) {
        guard !isHudMirrorMode && !isTunnel else { return }

        ctx.saveGState()
        // Skip ground sidewalks & cross-streets when riding high on an elevated bridge viaduct
        guard !isBridgeDeck else {
            ctx.restoreGState()
            return
        }

        // 2. Clean Matte xADAS Sidewalk Strips flanking the outer curbs (zero wireframe grid clutter!)
        let sidewalkW: CGFloat = isExpressway ? 1.4 : 3.4
        let vergeW: CGFloat = 4.0
        let sidewalkColor = isDark
            ? UIColor(red: 34/255, green: 39/255, blue: 48/255, alpha: 0.96)
            : UIColor(red: 229/255, green: 235/255, blue: 242/255, alpha: 0.96)
        let vergeColor = isDark
            ? UIColor(red: 22/255, green: 28/255, blue: 34/255, alpha: 0.65)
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

        // 3. Detailed 3D Intersections (Ngã ba / Ngã tư: flared corner fillets, cross-street asphalt, yellow centerline, stop bars & zebra crosswalks!)
        let branchAsphalt = isDark
            ? UIColor(red: 28/255, green: 37/255, blue: 52/255, alpha: 1.0)
            : UIColor(red: 78/255, green: 88/255, blue: 102/255, alpha: 1.0)
        let branchCurb = isDark
            ? UIColor(red: 64/255, green: 80/255, blue: 104/255, alpha: 0.94)
            : UIColor(red: 236/255, green: 241/255, blue: 247/255, alpha: 0.98)
        let paintWhite = unifiedTrafficWhite(isDark: isDark)
        let paintYellow = unifiedTrafficYellow()

        for br in branches {
            let halfW = br.widthM * 0.5
            let zNear = max(cam.nearZ, br.distM - halfW)
            let zFar = min(cam.farZ - 3.0, br.distM + halfW)
            guard zFar > zNear + 1.4 else { continue }
            let fade = uniformPaintFade(cam: cam, atZ: br.distM)
            guard fade > 0.06 else { continue }

            let arms: [Int] = (br.side == 0) ? [-1, 1] : [br.side]
            for armSide in arms {
                let edgeX = (armSide < 0) ? roadLeftXM : roadRightXM
                let innerX = (armSide < 0) ? (roadLeftXM + 0.8) : (roadRightXM - 0.8)
                let outerX = (armSide < 0) ? (roadLeftXM - 58.0) : (roadRightXM + 58.0)
                let x0 = min(innerX, outerX)
                let x1 = max(innerX, outerX)

                // Cross-street sidewalk & curb border + flared 3.2m corner fillets
                ctx.setFillColor(branchCurb.withAlphaComponent(fade).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: x0, x1Near: x1, zNear: max(cam.nearZ, zNear - 0.75), x0Far: x0, x1Far: x1, zFar: zFar + 0.75)

                // Cross-street asphalt carriageway + 2.6m corner turning-radius flare flares into main road
                ctx.setFillColor(branchAsphalt.withAlphaComponent(fade).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: x0, x1Near: x1, zNear: zNear, x0Far: x0, x1Far: x1, zFar: zFar)
                let flareOutX = (armSide < 0) ? (edgeX - 3.0) : (edgeX + 3.0)
                let flarePtsNear: [(CGFloat, CGFloat)] = [
                    (innerX, max(cam.nearZ, zNear - 2.6)),
                    (innerX, zNear + 0.3),
                    (flareOutX, zNear + 0.3)
                ]
                let flarePtsFar: [(CGFloat, CGFloat)] = [
                    (innerX, zFar - 0.3),
                    (innerX, min(cam.farZ - 2.0, zFar + 2.6)),
                    (flareOutX, zFar - 0.3)
                ]
                drawGroundPolygon(ctx: ctx, cam: cam, pts: flarePtsNear)
                drawGroundPolygon(ctx: ctx, cam: cam, pts: flarePtsFar)

                // Cross-arm Zebra Crosswalk (Vạch người đi bộ trên nhánh đường ngang, lùi 2.8m khỏi mép đường chính)
                let cwCenterX = (armSide < 0) ? (edgeX - 4.2) : (edgeX + 4.2)
                let cwX0 = cwCenterX - 1.4
                let cwX1 = cwCenterX + 1.4
                ctx.setFillColor(paintWhite.withAlphaComponent(paintWhite.cgColor.alpha * fade).cgColor)
                var sz = zNear + 0.55
                while sz + 0.44 <= zFar - 0.45 {
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: cwX0, x1Near: cwX1, zNear: sz, x0Far: cwX0, x1Far: cwX1, zFar: sz + 0.44)
                    sz += 0.88
                }

                // Cross-arm Solid White Stop Bar (Vạch dừng xe cho nhánh đường ngang)
                let stopX = (armSide < 0) ? (cwX0 - 1.8) : (cwX1 + 1.35)
                let midZ = (zNear + zFar) * 0.5
                if armSide < 0 {
                    // Approaching traffic from left drives on right-hand side (near half `zNear..midZ`)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: stopX, x1Near: stopX + 0.45, zNear: zNear + 0.35, x0Far: stopX, x1Far: stopX + 0.45, zFar: midZ - 0.15)
                } else {
                    // Approaching traffic from right drives on far half (`midZ..zFar`)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: stopX, x1Near: stopX + 0.45, zNear: midZ + 0.15, x0Far: stopX, x1Far: stopX + 0.45, zFar: zFar - 0.35)
                }

                // Cross-street Yellow Dashed Centerline starting cleanly behind the stop bar
                ctx.setFillColor(paintYellow.withAlphaComponent(paintYellow.cgColor.alpha * fade).cgColor)
                for seg in 0..<6 {
                    let d0 = 7.4 + CGFloat(seg) * 5.6
                    let d1 = d0 + 2.8
                    let bx0 = (armSide < 0) ? (edgeX - d1) : (edgeX + d0)
                    let bx1 = (armSide < 0) ? (edgeX - d0) : (edgeX + d1)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: bx0, x1Near: bx1, zNear: midZ - 0.10, x0Far: bx0, x1Far: bx1, zFar: midZ + 0.10)
                }
            }
        }

        // 4. Cast Ground Shadow on Sidewalks when an Elevated Overpass crosses ahead
        if let ovZ = overpassDistM, ovZ >= 6.0 && ovZ <= 130.0 {
            let shNear = max(cam.nearZ, ovZ - overpassWidthM * 0.55)
            let shFar = min(cam.farZ - 2.0, ovZ + overpassWidthM * 0.55)
            if shFar > shNear + 0.5 {
                ctx.setFillColor(UIColor.black.withAlphaComponent(isDark ? 0.32 : 0.20).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: roadLeftXM - 40, x1Near: roadRightXM + 40, zNear: shNear, x0Far: roadLeftXM - 40, x1Far: roadRightXM + 40, zFar: shFar)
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
        isBridgeDeck: Bool,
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
                    UIColor(red: 46/255, green: 51/255, blue: 60/255, alpha: 1).cgColor,
                    UIColor(red: 54/255, green: 60/255, blue: 70/255, alpha: 1).cgColor,
                    UIColor(red: 44/255, green: 49/255, blue: 58/255, alpha: 1).cgColor
                  ]
                : [
                    UIColor(red: 96/255, green: 106/255, blue: 120/255, alpha: 1).cgColor,
                    UIColor(red: 78/255, green: 88/255, blue: 102/255, alpha: 1).cgColor,
                    UIColor(red: 64/255, green: 73/255, blue: 86/255, alpha: 1).cgColor
                  ])
        if let roadGrad = CGGradient(colorsSpace: rgbColorSpace, colors: asphaltColors as CFArray, locations: [0, 0.52, 1]) {
            ctx.drawLinearGradient(roadGrad, start: CGPoint(x: cam.centerX, y: cam.horizonY), end: CGPoint(x: cam.centerX, y: cam.height), options: [])
        }

        // Subtle outer shoulder asphalt tone
        let shoulderTint = isDark
            ? UIColor(red: 15/255, green: 21/255, blue: 33/255, alpha: 0.40)
            : UIColor(red: 52/255, green: 60/255, blue: 72/255, alpha: 0.22)
        ctx.setFillColor(shoulderTint.cgColor)
        let rightShoulderPath = build3DRibbonPath(cam: cam, leftXM: forwardRightXM, rightXM: roadRightXM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
        let leftEdgeEndXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM
        let leftShoulderPath = build3DRibbonPath(cam: cam, leftXM: roadLeftXM, rightXM: leftEdgeEndXM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
        ctx.addPath(rightShoulderPath.cgPath)
        ctx.addPath(leftShoulderPath.cgPath)
        ctx.fillPath()

        if opposingLanes > 0 {
            let oppTint = isDark
                ? UIColor.black.withAlphaComponent(0.18)
                : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.12)
            ctx.setFillColor(oppTint.cgColor)
            let oppPath = build3DRibbonPath(cam: cam, leftXM: leftEdgeEndXM, rightXM: forwardLeftXM - medianGapM, zStart: cam.nearZ, zEnd: cam.farZ, steps: 18)
            ctx.addPath(oppPath.cgPath)
            ctx.fillPath()
        }

        // Subtle longitudinal tire-track wear strips inside each lane
        if !isHudMirrorMode {
            let trackColor = isDark
                ? UIColor.black.withAlphaComponent(0.13)
                : UIColor(red: 38/255, green: 46/255, blue: 58/255, alpha: 0.14)
            ctx.setFillColor(trackColor.cgColor)
            for laneIdx in 0..<laneCount {
                let lc = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                for wheelOff in [CGFloat(-0.82), CGFloat(0.82)] {
                    let strip = build3DRibbonPath(
                        cam: cam,
                        leftXM: lc + wheelOff - 0.26,
                        rightXM: lc + wheelOff + 0.26,
                        zStart: cam.nearZ,
                        zEnd: 92.0,
                        steps: 14
                    )
                    ctx.addPath(strip.cgPath)
                }
            }
            ctx.fillPath()
        }

        // Bridge Deck Steel Comb Expansion Joints (`khe co giãn mặt cầu thép`) every 28m when driving on an overpass!
        if isBridgeDeck && !isHudMirrorMode {
            let jointPeriod: CGFloat = 28.0
            let jOff = worldScrollMeters.truncatingRemainder(dividingBy: jointPeriod)
            var jz = jointPeriod - jOff
            while jz < 95.0 {
                if jz >= cam.nearZ {
                    let fade = cam.distanceFade(atZ: jz, fadeStartZ: 55.0)
                    ctx.setFillColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.42 * fade).cgColor)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: roadLeftXM, x1Near: roadRightXM, zNear: jz - 0.14, x0Far: roadLeftXM, x1Far: roadRightXM, zFar: jz + 0.14)
                    ctx.setFillColor(UIColor.black.withAlphaComponent(0.45 * fade).cgColor)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: roadLeftXM, x1Near: roadRightXM, zNear: jz - 0.03, x0Far: roadLeftXM, x1Far: roadRightXM, zFar: jz + 0.03)
                }
                jz += jointPeriod
            }
        }

        // Cast Overpass Shadow across our asphalt road when approaching a crossing flyover
        if let ovZ = cachedOsmContext.upcomingOverpassDistM, ovZ >= 6.0 && ovZ <= 130.0, !isHudMirrorMode {
            let shNear = max(cam.nearZ, ovZ - cachedOsmContext.upcomingOverpassWidthM * 0.55)
            let shFar = min(cam.farZ - 2.0, ovZ + cachedOsmContext.upcomingOverpassWidthM * 0.55)
            if shFar > shNear + 0.5 {
                ctx.setFillColor(UIColor.black.withAlphaComponent(isDark ? 0.36 : 0.24).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: roadLeftXM, x1Near: roadRightXM, zNear: shNear, x0Far: roadLeftXM, x1Far: roadRightXM, zFar: shFar)
            }
        }

        ctx.restoreGState()
    }

    private func draw3DEgoLaneCarpet(
        ctx: CGContext,
        cam: Adas3DCamera,
        egoLaneIndex: Int,
        startZ: CGFloat = 7.2,
        endZ: CGFloat = 76.0,
        hasLeadLock: Bool = false,
        glowBase: UIColor,
        isDark: Bool
    ) {
        // Signature xADAS Solid Vibrant Green Lead-Distance Trapezoid Carpet (`#22C55E`):
        // Locked cleanly from Ego Car's front bumper (`startZ`) directly to Lead Car's rear bumper (`endZ`)!
        let leftXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex)) + 0.42
        let rightXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex + 1)) - 0.42
        let clampedStartZ = max(cam.nearZ, startZ)
        let clampedEndZ = max(clampedStartZ + 3.0, min(105.0, endZ))
        let ribbonPath = build3DRibbonPath(cam: cam, leftXM: leftXM, rightXM: rightXM, zStart: clampedStartZ, zEnd: clampedEndZ, steps: 22)

        let yFar = cam.groundY(atZ: clampedEndZ)
        let yNear = cam.groundY(atZ: clampedStartZ)

        ctx.saveGState()
        ctx.addPath(ribbonPath.cgPath)
        ctx.clip()
        let farAlpha: CGFloat = hasLeadLock ? 0.78 : 0.08
        let midAlpha: CGFloat = hasLeadLock ? 0.84 : 0.62
        let nearAlpha: CGFloat = 0.88
        let ribbonColors: [CGColor] = [
            glowBase.withAlphaComponent(farAlpha).cgColor,
            glowBase.withAlphaComponent(midAlpha).cgColor,
            glowBase.withAlphaComponent(nearAlpha).cgColor
        ]
        if let rGrad = CGGradient(colorsSpace: rgbColorSpace, colors: ribbonColors as CFArray, locations: [0.0, 0.42, 1.0]) {
            ctx.drawLinearGradient(rGrad, start: CGPoint(x: cam.centerX, y: yFar), end: CGPoint(x: cam.centerX, y: yNear), options: [])
        }
        ctx.restoreGState()

        // Crisp luminous inner edges along the green carpet trapezoid for unmistakable 3D xADAS sharpness
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(hasLeadLock ? 0.35 : 0.18).cgColor)
        ctx.setLineWidth(1.1)
        ctx.addPath(ribbonPath.cgPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - 100% Uniform-Color QCVN 41:2019 3D Lane Markings (Zero Overlapping Quads, Exact Junction Breaks)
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
        crosswalkZ: CGFloat?,
        branches: [AdasSideBranch],
        ldwDirection: Int
    ) {
        let whitePaint = unifiedTrafficWhite(isDark: isDark)
        let yellowPaint = unifiedTrafficYellow()

        // Build sorted exclusion Z intervals `[z0, z1]` for open intersection boxes & zebra crosswalks
        func subtractIntervals(from base: (CGFloat, CGFloat), cuts: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
            var spans: [(CGFloat, CGFloat)] = [base]
            for (c0, c1) in cuts where c1 > c0 {
                var next: [(CGFloat, CGFloat)] = []
                for (s0, s1) in spans {
                    if c1 <= s0 || c0 >= s1 {
                        next.append((s0, s1))
                    } else {
                        if c0 > s0 + 0.20 { next.append((s0, c0)) }
                        if c1 < s1 - 0.20 { next.append((c1, s1)) }
                    }
                }
                spans = next
            }
            return spans
        }

        var interiorCuts: [(CGFloat, CGFloat)] = []
        var leftEdgeCuts: [(CGFloat, CGFloat)] = []
        var rightEdgeCuts: [(CGFloat, CGFloat)] = []
        var solidApproachZones: [(CGFloat, CGFloat)] = []

        if let cwZ = crosswalkZ {
            // Stop bar sits at `cwZ - 4.75 .. cwZ - 4.20`; crosswalk sits at `cwZ - 1.9 .. cwZ + 1.9`
            interiorCuts.append((cwZ - 4.80, cwZ + 2.35))
            solidApproachZones.append((max(cam.nearZ, cwZ - 26.0), cwZ - 4.80))
        }
        for br in branches {
            let halfW = br.widthM * 0.5
            let boxNear = br.distM - halfW - 1.2
            let boxFar = br.distM + halfW + 1.2
            // Full cross-streets & T-junctions open the internal lane lines across the junction box
            interiorCuts.append((boxNear, boxFar))
            solidApproachZones.append((max(cam.nearZ, boxNear - 22.0), boxNear))
            if br.side <= 0 {
                leftEdgeCuts.append((br.distM - halfW - 2.4, br.distM + halfW + 2.4))
            }
            if br.side >= 0 {
                rightEdgeCuts.append((br.distM - halfW - 2.4, br.distM + halfW + 2.4))
            }
        }

        // Draws ONE SINGLE monolithic closed polygon per continuous span `[s0, s1]` — ZERO overlapping quads, 100% uniform paint!
        func drawMonolithic3DLineSpan(atXM xM: CGFloat, halfWidthM: CGFloat, z0: CGFloat, z1: CGFloat, color: UIColor) {
            let a = max(cam.nearZ, z0)
            let b = min(132.0, z1)
            guard b > a + 0.25 else { return }

            let steps = max(4, min(26, Int(((b - a) / 4.5).rounded()) + 4))
            var leftPts: [CGPoint] = []
            var rightPts: [CGPoint] = []
            leftPts.reserveCapacity(steps + 1)
            rightPts.reserveCapacity(steps + 1)

            for s in 0...steps {
                let u = CGFloat(s) / CGFloat(steps)
                let z = a + (b - a) * (u * u)
                let minHalfM = max(halfWidthM, 0.46 / max(0.25, cam.pxPerMeter(atZ: z)))
                leftPts.append(cam.project(xM: xM - minHalfM, zM: z))
                rightPts.append(cam.project(xM: xM + minHalfM, zM: z))
            }

            let path = UIBezierPath()
            path.move(to: leftPts[0])
            for i in 1..<leftPts.count { path.addLine(to: leftPts[i]) }
            for i in stride(from: rightPts.count - 1, through: 0, by: -1) { path.addLine(to: rightPts[i]) }
            path.close()

            ctx.setFillColor(color.cgColor)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }

        func drawSolid3DLine(atXM xM: CGFloat, halfWidthM: CGFloat, color: UIColor, cuts: [(CGFloat, CGFloat)]) {
            let spans = subtractIntervals(from: (cam.nearZ, 128.0), cuts: cuts)
            for (s0, s1) in spans {
                drawMonolithic3DLineSpan(atXM: xM, halfWidthM: halfWidthM, z0: s0, z1: s1, color: color)
            }
        }

        // Draws exact-clipped 3D metric dashes (NEVER overlapping solid approach spans, crosswalks, or junction boxes!)
        // + Gap-centered 3D Cat's-Eye Reflective Studs strictly in the empty asphalt gap between dashes!
        func drawDashed3DLine(
            atXM xM: CGFloat,
            halfWidthM: CGFloat,
            color: UIColor,
            dashLenM: CGFloat = 3.0,
            gapLenM: CGFloat = 5.0,
            solidBeforeJunction: Bool = true,
            placeGapStuds: Bool = false,
            studIsAmber: Bool = false
        ) {
            var dashCuts = interiorCuts
            if solidBeforeJunction {
                let cleanSolidSpans = subtractIntervals(from: (cam.nearZ, 120.0), cuts: interiorCuts)
                for (az0, az1) in solidApproachZones where az1 > az0 + 0.5 {
                    for (cs0, cs1) in cleanSolidSpans {
                        let clipped0 = max(az0, cs0)
                        let clipped1 = min(az1, cs1)
                        if clipped1 > clipped0 + 0.5 {
                            drawMonolithic3DLineSpan(atXM: xM, halfWidthM: halfWidthM, z0: clipped0, z1: clipped1, color: color)
                        }
                    }
                    dashCuts.append((az0 - 0.15, az1 + 0.15))
                }
            }

            let period = dashLenM + gapLenM
            let phase = worldScrollMeters.truncatingRemainder(dividingBy: period)
            var zStart = -phase
            let studColor = studIsAmber
                ? UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 1)
                : UIColor(red: 226/255, green: 242/255, blue: 255/255, alpha: 1)

            while zStart < 124.0 {
                let raw0 = max(cam.nearZ, zStart)
                let raw1 = min(124.0, zStart + dashLenM)
                if raw1 > raw0 + 0.18 {
                    let validPieces = subtractIntervals(from: (raw0, raw1), cuts: dashCuts)
                    for (p0, p1) in validPieces where p1 > p0 + 0.18 {
                        let zMid = (p0 + p1) * 0.5
                        let minHalfM = max(halfWidthM, 0.45 / max(0.25, cam.pxPerMeter(atZ: zMid)))
                        ctx.setFillColor(color.cgColor)
                        drawGroundQuad(ctx: ctx, cam: cam, x0Near: xM - minHalfM, x1Near: xM + minHalfM, zNear: p0, x0Far: xM - minHalfM, x1Far: xM + minHalfM, zFar: p1)
                    }
                }

                // Cat's-Eye Reflector strictly at the MIDPOINT OF THE EMPTY ASPHALT GAP (NEVER overlapping paint!)
                if placeGapStuds && !isHudMirrorMode {
                    let studZ = zStart + dashLenM + gapLenM * 0.5
                    if studZ >= cam.nearZ + 0.8 && studZ <= 74.0 {
                        let blocked = dashCuts.contains { studZ >= ($0.0 - 0.5) && studZ <= ($0.1 + 0.5) }
                        if !blocked {
                            let p = cam.project(xM: xM, heightM: 0.015, zM: studZ)
                            if p.x > -4 && p.x < cam.width + 4 {
                                let ppm = cam.pxPerMeter(atZ: studZ)
                                let sw = max(1.5, min(5.4, ppm * 0.14))
                                let sh = max(0.9, min(2.8, ppm * 0.065))
                                let isLit = (beamMaxZ > 0 && studZ <= beamMaxZ)
                                ctx.setFillColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.82).cgColor)
                                ctx.fill(CGRect(x: p.x - sw * 0.55, y: p.y - sh * 0.45, width: sw * 1.10, height: sh * 1.0))
                                ctx.setFillColor(studColor.withAlphaComponent(isNightGlow ? 0.95 : 0.85).cgColor)
                                ctx.fill(CGRect(x: p.x - sw * 0.40, y: p.y - sh * 0.50, width: sw * 0.80, height: sh * 0.72))
                                if isNightGlow && isLit && sw >= 2.1 {
                                    ctx.saveGState()
                                    ctx.setBlendMode(.screen)
                                    let gCols: [CGColor] = [studColor.withAlphaComponent(0.45).cgColor, studColor.withAlphaComponent(0.0).cgColor]
                                    if let gg = CGGradient(colorsSpace: rgbColorSpace, colors: gCols as CFArray, locations: [0, 1]) {
                                        ctx.drawRadialGradient(gg, startCenter: p, startRadius: 0.4, endCenter: p, endRadius: sw * 1.7, options: [])
                                    }
                                    ctx.restoreGState()
                                }
                            }
                        }
                    }
                }

                zStart += period
            }
        }

        ctx.saveGState()

        // 1. Right Outer Solid White Edge Line (Vạch 3.1a QCVN)
        drawSolid3DLine(atXM: forwardRightXM, halfWidthM: 0.105, color: whitePaint, cuts: rightEdgeCuts)

        // 2. Centerline / Left Carriageway Boundary (QCVN 1.1 / 1.3 / 3D Median)
        if isOneWay {
            // Vietnamese Expressway / One-Way Boulevard: crisp Solid Yellow Left Edge Line
            drawSolid3DLine(atXM: forwardLeftXM, halfWidthM: 0.105, color: yellowPaint, cuts: leftEdgeCuts)
        } else {
            let leftOuterCarriageXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM
            drawSolid3DLine(atXM: leftOuterCarriageXM, halfWidthM: 0.10, color: whitePaint, cuts: leftEdgeCuts)

            let centerXM = forwardLeftXM - medianGapM * 0.5
            if isExpressway || laneCount >= 3 {
                // Double Solid Yellow Centerline (Vạch 1.3 QCVN — 100% uniform yellow, breaks cleanly across intersections)
                let sep: CGFloat = 0.16
                drawSolid3DLine(atXM: centerXM - sep, halfWidthM: 0.082, color: yellowPaint, cuts: interiorCuts)
                drawSolid3DLine(atXM: centerXM + sep, halfWidthM: 0.082, color: yellowPaint, cuts: interiorCuts)

                // Raised 3D Concrete Jersey Median Barrier on Expressways / Major Bridges
                if isExpressway && !isHudMirrorMode {
                    let medianTopCol = isDark
                        ? UIColor(red: 94/255, green: 109/255, blue: 130/255, alpha: 0.95)
                        : UIColor(red: 218/255, green: 224/255, blue: 232/255, alpha: 0.98)
                    let medianSideCol = isDark
                        ? UIColor(red: 48/255, green: 59/255, blue: 76/255, alpha: 0.98)
                        : UIColor(red: 148/255, green: 158/255, blue: 172/255, alpha: 0.98)
                    let medianSpans = subtractIntervals(from: (cam.nearZ, 110.0), cuts: interiorCuts)
                    for (ms0, ms1) in medianSpans where ms1 > ms0 + 1.0 {
                        let wallPath = UIBezierPath()
                        let steps = max(4, Int(((ms1 - ms0) / 5.0).rounded()) + 3)
                        for s in 0...steps {
                            let z = ms0 + (ms1 - ms0) * (CGFloat(s) / CGFloat(steps))
                            let pt = cam.project(xM: centerXM + 0.12, heightM: 0, zM: z)
                            if s == 0 { wallPath.move(to: pt) } else { wallPath.addLine(to: pt) }
                        }
                        for s in stride(from: steps, through: 0, by: -1) {
                            let z = ms0 + (ms1 - ms0) * (CGFloat(s) / CGFloat(steps))
                            wallPath.addLine(to: cam.project(xM: centerXM + 0.09, heightM: 0.44, zM: z))
                        }
                        wallPath.close()
                        ctx.setFillColor(medianSideCol.cgColor)
                        ctx.addPath(wallPath.cgPath)
                        ctx.fillPath()

                        let topPath = build3DRibbonPath(cam: cam, leftXM: centerXM - 0.09, rightXM: centerXM + 0.09, zStart: ms0, zEnd: ms1, heightM: 0.44, steps: steps)
                        ctx.setFillColor(medianTopCol.cgColor)
                        ctx.addPath(topPath.cgPath)
                        ctx.fillPath()
                    }
                }
            } else {
                // Standard 2-lane two-way road: Crisp xADAS Dashed Yellow Centerline (Vạch 1.1) -> Solid Yellow approaching junction
                drawDashed3DLine(
                    atXM: centerXM,
                    halfWidthM: 0.105,
                    color: yellowPaint,
                    dashLenM: 3.0,
                    gapLenM: 4.5,
                    solidBeforeJunction: true,
                    placeGapStuds: false,
                    studIsAmber: true
                )
            }

            // Opposing carriageway internal dashed white dividers (same unified white paint!)
            if opposingLanes >= 2 {
                for k in 1..<opposingLanes {
                    let oppDivXM = forwardLeftXM - medianGapM - CGFloat(k) * cam.laneWidthM
                    drawDashed3DLine(
                        atXM: oppDivXM,
                        halfWidthM: 0.095,
                        color: whitePaint,
                        dashLenM: 3.0,
                        gapLenM: 5.0,
                        solidBeforeJunction: false,
                        placeGapStuds: false
                    )
                }
            }
        }

        // 3. Same-Direction Forward Lane Dividers (Razor-sharp xADAS pure white dashes -> solid white pre-junction channelization!)
        for laneIdx in 1..<laneCount {
            let divXM = cam.laneSlotXMeters(CGFloat(laneIdx))
            drawDashed3DLine(
                atXM: divXM,
                halfWidthM: 0.105,
                color: whitePaint,
                dashLenM: 3.0,
                gapLenM: 5.0,
                solidBeforeJunction: true,
                placeGapStuds: false,
                studIsAmber: false
            )
        }

        // 4. Lane Departure Warning (LDW) glowing animated 3D rail on crossed ego boundary
        if ldwDirection != 0 {
            let ldwXM = cam.laneSlotXMeters(CGFloat(ldwDirection < 0 ? egoLaneIndex : (egoLaneIndex + 1)))
            let pulse = 0.65 + 0.35 * sin(pulsePhase * 1.4)
            let railPath = build3DRibbonPath(cam: cam, leftXM: ldwXM - 0.15, rightXM: ldwXM + 0.15, zStart: cam.nearZ, zEnd: 92.0, steps: 20)
            ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.88 * pulse).cgColor)
            ctx.addPath(railPath.cgPath)
            ctx.fillPath()
        }

        ctx.restoreGState()
    }

    // MARK: - 100% Uniform-Color 3D Road Surface Markings (Disjoint Non-Overlapping Zones)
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
            switch laneCount {
            case 2:
                tokens = ["left;through", "through;right"]
            case 3:
                tokens = ["left;through", "through", "through;right"]
            default:
                tokens = ["left", "through", "through", "through;right"]
            }
        }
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

    @discardableResult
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
        branches: [AdasSideBranch],
        isRedLightOrStop: Bool,
        navTurnDirection: Int,
        navTurnDistM: Int?,
        isDark: Bool,
        isNightGlow: Bool
    ) -> [(CGFloat, CGFloat)] {
        let paintWhite = unifiedTrafficWhite(isDark: isDark)
        let activeNavColor = UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 0.97)
        let navApproachActive = (navTurnDirection != 0) && ((navTurnDistM ?? 999) <= 250)

        var occupiedZones: [(CGFloat, CGFloat)] = []
        if let cwZ = crosswalkZ {
            // Reserve entire crosswalk + stop bar + diamond zone (`cwZ - 19.5 .. cwZ + 4.0`)
            occupiedZones.append((cwZ - 19.5, cwZ + 4.0))
        }
        for br in branches {
            let halfW = br.widthM * 0.5
            occupiedZones.append((br.distM - halfW - 3.0, br.distM + halfW + 3.0))
        }

        func isZoneFree(centerZ: CGFloat, halfSpan: CGFloat) -> Bool {
            !occupiedZones.contains { (centerZ + halfSpan) >= $0.0 && (centerZ - halfSpan) <= $0.1 }
        }

        // 1. 3D Zebra Crosswalk (Vạch 7.6), Solid Stop Line (Vạch 7.1), Hollow Filled Diamond (Vạch 7.8) & Yellow Speed Bars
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

        // 2. 3D Painted Lane Turn Arrows (QCVN 9.3) in EVERY lane — 100% uniform white paint, strictly disjoint from crosswalks & intersections!
        let arrowSpacingM: CGFloat = 36.0
        let arrowScrollOff = worldScrollMeters.truncatingRemainder(dividingBy: arrowSpacingM)
        var arrowZs: [CGFloat] = []

        // If approaching an intersection/crosswalk, place one dedicated approach arrow row 11.5m before the stop bar / junction box
        if let cwZ = crosswalkZ {
            let preCwArrowZ = cwZ - 10.5
            if preCwArrowZ >= 7.5 && preCwArrowZ <= 86.0 {
                arrowZs.append(preCwArrowZ)
                occupiedZones.append((preCwArrowZ - 3.8, preCwArrowZ + 3.8))
            }
        } else if let nearBr = branches.last, nearBr.distM - nearBr.widthM * 0.5 - 8.5 >= 7.5 {
            let preBrArrowZ = nearBr.distM - nearBr.widthM * 0.5 - 8.5
            if preBrArrowZ <= 86.0 {
                arrowZs.append(preBrArrowZ)
                occupiedZones.append((preBrArrowZ - 3.8, preBrArrowZ + 3.8))
            }
        }

        var az = (17.0 - arrowScrollOff).truncatingRemainder(dividingBy: arrowSpacingM)
        if az < 7.5 { az += arrowSpacingM }
        while az < 88.0 {
            if isZoneFree(centerZ: az, halfSpan: 4.2) {
                arrowZs.append(az)
                occupiedZones.append((az - 3.8, az + 3.8))
            }
            az += arrowSpacingM
        }

        ctx.saveGState()
        for zM in arrowZs {
            let fade = uniformPaintFade(cam: cam, atZ: zM)
            guard fade > 0.08 else { continue }
            let rowWhite = paintWhite.withAlphaComponent(paintWhite.cgColor.alpha * fade)

            for laneIdx in 0..<laneCount {
                let token = turnLanes[min(laneIdx, turnLanes.count - 1)]
                let laneCenterXM = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let isRecommendedTurnLane = navApproachActive && (
                    (navTurnDirection < 0 && laneIdx == 0) ||
                    (navTurnDirection > 0 && laneIdx == laneCount - 1)
                )
                let arrowColor = isRecommendedTurnLane
                    ? activeNavColor.withAlphaComponent(activeNavColor.cgColor.alpha * fade)
                    : rowWhite
                draw3DPaintedLaneArrow(
                    ctx: ctx,
                    cam: cam,
                    centerXM: laneCenterXM,
                    centerZM: zM,
                    token: token,
                    color: arrowColor,
                    isHighlighted: isRecommendedTurnLane
                )
            }

            // Opposing lane arrows use the EXACT SAME unified white road paint (no faded ghost mismatch!)
            if opposingLanes > 0 {
                for oppIdx in 0..<opposingLanes {
                    let oppCenterXM = forwardLeftXM - medianGapM - (CGFloat(oppIdx) + 0.5) * cam.laneWidthM
                    draw3DPaintedLaneArrow(
                        ctx: ctx,
                        cam: cam,
                        centerXM: oppCenterXM,
                        centerZM: zM,
                        token: "opposing_through",
                        color: rowWhite,
                        isHighlighted: false
                    )
                }
            }
        }
        ctx.restoreGState()

        // 3. 3D Painted Speed Limit Stencil (`50`, `60`, `80`, `100`, `120`) — SAME unified white paint, strictly disjoint from all arrows & crosswalks!
        if !isHudMirrorMode && speedLimitKmh >= 30 {
            let stencilPeriod: CGFloat = 72.0
            let sOff = worldScrollMeters.truncatingRemainder(dividingBy: stencilPeriod)
            var sz = (35.0 - sOff).truncatingRemainder(dividingBy: stencilPeriod)
            if sz < 8.5 { sz += stencilPeriod }
            while sz < 78.0 {
                if isZoneFree(centerZ: sz, halfSpan: 5.0) {
                    let fade = uniformPaintFade(cam: cam, atZ: sz)
                    if fade > 0.10 {
                        let egoCenterXM = cam.laneSlotXMeters(CGFloat(egoLaneIndex) + 0.5)
                        draw3DSpeedLimitStencil(
                            ctx: ctx,
                            cam: cam,
                            centerXM: egoCenterXM,
                            centerZM: sz,
                            speedLimitKmh: speedLimitKmh,
                            paintColor: paintWhite.withAlphaComponent(paintWhite.cgColor.alpha * fade)
                        )
                        occupiedZones.append((sz - 4.2, sz + 4.2))
                    }
                }
                sz += stencilPeriod
            }
        }

        return occupiedZones
    }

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

        // Build ONE single `CGMutablePath` per arrow so compound branches (e.g. straight + left) NEVER double-alpha overlap!
        let compound = CGMutablePath()
        func addPoly(_ localPts: [(CGFloat, CGFloat)]) {
            guard localPts.count >= 3 else { return }
            let p0 = cam.project(xM: centerXM + localPts[0].0, zM: centerZM + localPts[0].1)
            compound.move(to: p0)
            for i in 1..<localPts.count {
                compound.addLine(to: cam.project(xM: centerXM + localPts[i].0, zM: centerZM + localPts[i].1))
            }
            compound.closeSubpath()
        }

        if isOpposing {
            addPoly([(-0.17, 2.3), (0.17, 2.3), (0.17, -0.65), (-0.17, -0.65)])
            addPoly([(0.0, -2.5), (-0.58, -0.65), (0.58, -0.65)])
        } else {
            if hasThrough || (!hasLeft && !hasRight && !hasReverse) {
                addPoly([(-0.17, -2.45), (0.17, -2.45), (0.17, 0.85), (-0.17, 0.85)])
                addPoly([(0.0, 2.75), (-0.60, 0.85), (0.60, 0.85)])
            }
            if hasLeft {
                if !hasThrough {
                    addPoly([(-0.17, -2.40), (0.17, -2.40), (0.17, 0.45), (-0.17, 0.45)])
                    addPoly([(-0.17, 0.12), (0.17, 0.45), (-0.54, 1.24), (-0.70, 0.82)])
                    addPoly([(-1.14, 1.38), (-0.36, 1.72), (-0.62, 0.44)])
                } else {
                    addPoly([(-0.17, -0.45), (-0.17, 0.08), (-0.64, 0.78), (-0.78, 0.34)])
                    addPoly([(-1.16, 0.92), (-0.42, 1.18), (-0.74, -0.02)])
                }
            }
            if hasRight {
                if !hasThrough {
                    addPoly([(-0.17, -2.40), (0.17, -2.40), (0.17, 0.45), (-0.17, 0.45)])
                    addPoly([(0.17, 0.12), (-0.17, 0.45), (0.54, 1.24), (0.70, 0.82)])
                    addPoly([(1.14, 1.38), (0.36, 1.72), (0.62, 0.44)])
                } else {
                    addPoly([(0.17, -0.45), (0.17, 0.08), (0.64, 0.78), (0.78, 0.34)])
                    addPoly([(1.16, 0.92), (0.42, 1.18), (0.74, -0.02)])
                }
            }
            if hasReverse && !hasLeft {
                addPoly([(0.16, -2.1), (0.48, -2.1), (0.48, 1.15), (0.16, 1.15)])
                addPoly([(-0.62, 1.15), (0.48, 1.15), (0.48, 1.65), (-0.62, 1.65)])
                addPoly([(-0.62, -0.35), (-0.30, -0.35), (-0.30, 1.15), (-0.62, 1.15)])
                addPoly([(-0.46, -1.65), (-0.96, -0.35), (0.04, -0.35)])
            }
        }

        ctx.saveGState()
        if isHighlighted {
            ctx.setShadow(offset: .zero, blur: 6.0, color: color.withAlphaComponent(0.75).cgColor)
        }
        // Crisp dark asphalt contrast outline so 3D painted lane arrows NEVER look blurry or washed out!
        ctx.setStrokeColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.78).cgColor)
        ctx.setLineWidth(1.3)
        ctx.setLineJoin(.round)
        ctx.setFillColor(color.cgColor)
        ctx.addPath(compound)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
    }

    private func draw3DSpeedLimitStencil(
        ctx: CGContext,
        cam: Adas3DCamera,
        centerXM: CGFloat,
        centerZM: CGFloat,
        speedLimitKmh: Int,
        paintColor: UIColor
    ) {
        let p = cam.project(xM: centerXM, zM: centerZM)
        let ppm = cam.pxPerMeter(atZ: centerZM)
        guard ppm >= 3.0 else { return }

        // True 3D camera-projected ground oval ring (32 projected world vertices -> 100% crisp perspective, zero bitmap squish blur!)
        let rxM: CGFloat = 1.06
        let rzM: CGFloat = 2.45
        let ringPath = UIBezierPath()
        let ringSteps = 32
        for s in 0..<ringSteps {
            let ang = (CGFloat(s) / CGFloat(ringSteps)) * (.pi * 2.0)
            let pt = cam.project(xM: centerXM + cos(ang) * rxM, zM: centerZM + sin(ang) * rzM)
            if s == 0 { ringPath.move(to: pt) } else { ringPath.addLine(to: pt) }
        }
        ringPath.close()

        ctx.saveGState()
        // Dark contrast casing + crisp QCVN red-and-white road stencil ring
        ctx.setStrokeColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.75).cgColor)
        ctx.setLineWidth(max(3.2, ppm * 0.24))
        ctx.addPath(ringPath.cgPath)
        ctx.strokePath()

        ctx.setStrokeColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: paintColor.cgColor.alpha * 0.92).cgColor)
        ctx.setLineWidth(max(2.0, ppm * 0.16))
        ctx.addPath(ringPath.cgPath)
        ctx.strokePath()

        ctx.translateBy(x: p.x, y: p.y)
        ctx.scaleBy(x: 1.0, y: 0.50)
        let radius = max(13.0, min(42.0, ppm * 1.04))
        let txt = "\(speedLimitKmh)" as NSString
        let fontSize = radius * (speedLimitKmh >= 100 ? 0.88 : 1.06)
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .black)
        let sh = NSShadow()
        sh.shadowColor = UIColor.black.withAlphaComponent(0.70)
        sh.shadowBlurRadius = 1.5
        sh.shadowOffset = CGSize(width: 0, height: 1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: paintColor,
            .shadow: sh
        ]
        let sz = txt.size(withAttributes: attrs)
        txt.draw(at: CGPoint(x: -sz.width * 0.5, y: -sz.height * 0.5), withAttributes: attrs)
        ctx.restoreGState()
    }

    // MARK: - Lifelike Erected 3D Standing Cantilever Traffic Light Poles (`Cây đèn đỏ dựng 3D`) & xADAS Cockpit Header
    private func draw3DStandingTrafficLightPoles(
        ctx: CGContext,
        cam: Adas3DCamera,
        signalZ: CGFloat,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        laneCount: Int,
        isOneWay: Bool,
        activeState: String?,
        isNightGlow: Bool,
        isDark: Bool
    ) {
        guard signalZ >= cam.nearZ + 1.5 && signalZ <= 112.0 else { return }
        let fade = cam.distanceFade(atZ: signalZ, fadeStartZ: 82.0)
        let ppm = cam.pxPerMeter(atZ: signalZ)
        guard fade > 0.08 && ppm >= 1.3 else { return }

        let resolvedState = activeState ?? "Xanh"
        let isRed = (resolvedState == "Đỏ")
        let isAmber = (resolvedState == "Vàng")
        let isGreen = !isRed && !isAmber

        ctx.saveGState()

        // Helper to draw a realistic 3D Hooded 3-Aspect Signal Housing (Horizontal overhead OR Vertical pole-mounted)
        func drawSignalHousing(at center3D: CGPoint, horizontal: Bool, scale: CGFloat) {
            let wBox = (horizontal ? 24.0 : 9.6) * scale
            let hBox = (horizontal ? 9.6 : 23.0) * scale
            let boxRect = CGRect(x: center3D.x - wBox * 0.5, y: center3D.y - hBox * 0.5, width: wBox, height: hBox)
            let backPlate = boxRect.insetBy(dx: -1.4 * scale, dy: -1.4 * scale)

            // 3D extruded housing back shadow
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.55 * fade).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: backPlate.offsetBy(dx: 1.2 * scale, dy: 1.4 * scale), cornerRadius: 2.6 * scale).cgPath)
            ctx.fillPath()

            // White QCVN retroreflective border plate + matte black 3D signal body
            ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.98 * fade).cgColor)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.94 * fade).cgColor)
            ctx.setLineWidth(max(1.0, 1.15 * scale))
            ctx.addPath(UIBezierPath(roundedRect: backPlate, cornerRadius: 2.4 * scale).cgPath)
            ctx.drawPath(using: .fillStroke)

            let lensR = max(1.6, 2.75 * scale)
            let positions: [CGPoint]
            if horizontal {
                positions = [
                    CGPoint(x: boxRect.minX + wBox * 0.20, y: boxRect.midY),
                    CGPoint(x: boxRect.midX, y: boxRect.midY),
                    CGPoint(x: boxRect.maxX - wBox * 0.20, y: boxRect.midY)
                ]
            } else {
                positions = [
                    CGPoint(x: boxRect.midX, y: boxRect.minY + hBox * 0.20),
                    CGPoint(x: boxRect.midX, y: boxRect.midY),
                    CGPoint(x: boxRect.midX, y: boxRect.maxY - hBox * 0.20)
                ]
            }

            let states = [isRed, isAmber, isGreen]
            let onColors: [UIColor] = [
                UIColor(red: 255/255, green: 59/255, blue: 48/255, alpha: fade),
                UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: fade),
                UIColor(red: 34/255, green: 197/255, blue: 94/255, alpha: fade)
            ]
            let offColors: [UIColor] = [
                UIColor(red: 68/255, green: 24/255, blue: 28/255, alpha: 0.90 * fade),
                UIColor(red: 68/255, green: 54/255, blue: 20/255, alpha: 0.90 * fade),
                UIColor(red: 18/255, green: 58/255, blue: 38/255, alpha: 0.90 * fade)
            ]

            for i in 0..<3 {
                let lp = positions[i]
                // Sun visor hood arch above each lens
                ctx.setStrokeColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 0.95 * fade).cgColor)
                ctx.setLineWidth(max(0.8, 0.9 * scale))
                ctx.beginPath()
                ctx.addArc(center: lp, radius: lensR * 1.15, startAngle: .pi, endAngle: 0, clockwise: false)
                ctx.strokePath()

                let col = states[i] ? onColors[i] : offColors[i]
                ctx.setFillColor(col.cgColor)
                ctx.fillEllipse(in: CGRect(x: lp.x - lensR, y: lp.y - lensR, width: lensR * 2, height: lensR * 2))

                if states[i] {
                    // Radial volumetric LED light bloom
                    ctx.saveGState()
                    ctx.setBlendMode(.screen)
                    let bloomCols: [CGColor] = [
                        UIColor.white.withAlphaComponent(0.85 * fade).cgColor,
                        col.withAlphaComponent(0.55 * fade).cgColor,
                        col.withAlphaComponent(0.0).cgColor
                    ]
                    if let bg = CGGradient(colorsSpace: rgbColorSpace, colors: bloomCols as CFArray, locations: [0.0, 0.35, 1.0]) {
                        ctx.drawRadialGradient(bg, startCenter: lp, startRadius: 0.4, endCenter: lp, endRadius: lensR * (isNightGlow ? 3.8 : 2.6), options: [])
                    }
                    ctx.restoreGState()
                }
            }
        }

        // 1. Primary Right-Side 3D Standing Cantilever Traffic Light Mast
        let rightPoleX = roadRightXM + 1.15
        let armReachX = cam.laneSlotXMeters(max(0.5, CGFloat(laneCount) * 0.42))
        let pGround = cam.project(xM: rightPoleX, heightM: 0, zM: signalZ)
        let pPlinth = cam.project(xM: rightPoleX, heightM: 0.48, zM: signalZ)
        let pShoulder = cam.project(xM: rightPoleX, heightM: 5.55, zM: signalZ)
        let pFinial = cam.project(xM: rightPoleX, heightM: 6.05, zM: signalZ)
        let pArmTip = cam.project(xM: armReachX, heightM: 5.58, zM: signalZ)
        let pArmMid = cam.project(xM: (rightPoleX + armReachX) * 0.5, heightM: 5.57, zM: signalZ)
        let pEyeBox = cam.project(xM: rightPoleX - 0.16, heightM: 2.95, zM: signalZ)

        let unitScale = max(0.52, min(1.85, ppm * 0.12))
        let poleW = max(2.2, ppm * 0.22)

        // Contact ground shadow + 3D Concrete Foundation Pedestal
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.34 * fade).cgColor)
        ctx.fillEllipse(in: CGRect(x: pGround.x - poleW * 2.2, y: pGround.y - poleW * 0.6, width: poleW * 4.4, height: poleW * 1.2))

        let plBL = cam.project(xM: rightPoleX - 0.28, heightM: 0, zM: signalZ)
        let plBR = cam.project(xM: rightPoleX + 0.28, heightM: 0, zM: signalZ)
        let plTR = cam.project(xM: rightPoleX + 0.22, heightM: 0.48, zM: signalZ)
        let plTL = cam.project(xM: rightPoleX - 0.22, heightM: 0.48, zM: signalZ)
        ctx.setFillColor(UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.96 * fade).cgColor)
        ctx.beginPath()
        ctx.move(to: plBL); ctx.addLine(to: plBR); ctx.addLine(to: plTR); ctx.addLine(to: plTL); ctx.closePath()
        ctx.fillPath()

        // Shaded 3D Cylindrical Galvanized Steel Vertical Pole + Overhead Cantilever Arm + Diagonal Stay Rod
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(UIColor(red: 38/255, green: 50/255, blue: 68/255, alpha: 0.98 * fade).cgColor)
        ctx.setLineWidth(poleW)
        ctx.beginPath()
        ctx.move(to: pPlinth); ctx.addLine(to: pFinial)
        ctx.move(to: pShoulder); ctx.addLine(to: pArmTip)
        ctx.strokePath()

        // 3D Cylindrical Metallic Highlight Stripe
        ctx.setStrokeColor(UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 0.92 * fade).cgColor)
        ctx.setLineWidth(max(1.0, poleW * 0.42))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: pPlinth.x - poleW * 0.18, y: pPlinth.y))
        ctx.addLine(to: CGPoint(x: pFinial.x - poleW * 0.18, y: pFinial.y))
        ctx.move(to: CGPoint(x: pShoulder.x, y: pShoulder.y - poleW * 0.18))
        ctx.addLine(to: CGPoint(x: pArmTip.x, y: pArmTip.y - poleW * 0.18))
        ctx.strokePath()

        // Upper diagonal steel tension cable + lower knee-brace
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.85 * fade).cgColor)
        ctx.setLineWidth(max(0.9, poleW * 0.34))
        ctx.beginPath()
        ctx.move(to: pFinial); ctx.addLine(to: pArmMid)
        let pBraceBot = cam.project(xM: rightPoleX, heightM: 4.75, zM: signalZ)
        let pBraceArm = cam.project(xM: rightPoleX - 0.95, heightM: 5.55, zM: signalZ)
        ctx.move(to: pBraceBot); ctx.addLine(to: pBraceArm)
        ctx.strokePath()

        // Draw Primary Overhead 3D Horizontal Signal Head + Eye-Level Vertical Pole Signal Head!
        drawSignalHousing(at: pArmMid, horizontal: true, scale: unitScale * 1.05)
        drawSignalHousing(at: pEyeBox, horizontal: false, scale: unitScale * 0.82)

        // 2. Companion Left-Side 3D Standing Signal Pole on Multi-Lane / One-Way Boulevards
        if laneCount >= 3 || isOneWay {
            let leftPoleX = roadLeftXM - 1.05
            let lpGround = cam.project(xM: leftPoleX, heightM: 0, zM: signalZ)
            let lpTop = cam.project(xM: leftPoleX, heightM: 3.90, zM: signalZ)
            let lpHead = cam.project(xM: leftPoleX + 0.15, heightM: 3.45, zM: signalZ)
            if lpGround.x >= -15 {
                ctx.setFillColor(UIColor.black.withAlphaComponent(0.30 * fade).cgColor)
                ctx.fillEllipse(in: CGRect(x: lpGround.x - poleW * 1.8, y: lpGround.y - poleW * 0.5, width: poleW * 3.6, height: poleW))

                ctx.setStrokeColor(UIColor(red: 45/255, green: 58/255, blue: 78/255, alpha: 0.96 * fade).cgColor)
                ctx.setLineWidth(max(1.8, poleW * 0.82))
                ctx.beginPath(); ctx.move(to: lpGround); ctx.addLine(to: lpTop); ctx.strokePath()

                ctx.setStrokeColor(UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 0.88 * fade).cgColor)
                ctx.setLineWidth(max(0.9, poleW * 0.34))
                ctx.beginPath(); ctx.move(to: CGPoint(x: lpGround.x - 0.5, y: lpGround.y)); ctx.addLine(to: CGPoint(x: lpTop.x - 0.5, y: lpTop.y)); ctx.strokePath()

                drawSignalHousing(at: lpHead, horizontal: false, scale: unitScale * 0.84)
            }
        }

        ctx.restoreGState()
    }

    /// Compact xADAS / qmpilot Frosted Driver-Assist Header Capsule (`🟢 Đang hỗ trợ lái | ANE`)
    private func drawXAdasAssistHeader(ctx: CGContext, centerX: CGFloat, topY: CGFloat, snap: TelemetrySnapshot) {
        let statusText: String
        if snap.navTurnDirection != 0, let d = snap.navTurnDistanceMeters, d <= 250 {
            statusText = snap.navTurnDirection < 0 ? "Chuẩn bị chuyển làn trái • \(d)m" : "Chuẩn bị chuyển làn phải • \(d)m"
        } else if snap.aiCameraActive {
            statusText = "Đang hỗ trợ lái"
        } else {
            statusText = "LaneView xADAS 3D"
        }
        let hwTag = snap.laneSegmentationActive ? "SEG+ANE" : (snap.neuralDepthActive ? "3D+ANE" : "GPU")

        let font = UIFont.systemFont(ofSize: 12.0, weight: .bold)
        let tagFont = UIFont.monospacedSystemFont(ofSize: 9.5, weight: .heavy)
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let tagAttrs: [NSAttributedString.Key: Any] = [.font: tagFont, .foregroundColor: UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1)]

        let tSz = (statusText as NSString).size(withAttributes: textAttrs)
        let hSz = (hwTag as NSString).size(withAttributes: tagAttrs)
        let pillH: CGFloat = 28.0
        let pillW = 28.0 + tSz.width + 14.0 + hSz.width + 18.0
        let pillRect = CGRect(x: centerX - pillW * 0.5, y: topY, width: pillW, height: pillH)

        ctx.saveGState()
        ctx.setFillColor(UIColor(red: 18/255, green: 22/255, blue: 29/255, alpha: 0.90).cgColor)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: pillH * 0.5).cgPath)
        ctx.drawPath(using: .fillStroke)

        // Glowing xADAS green active steering disc on the left
        let discR: CGFloat = 9.0
        let discCenter = CGPoint(x: pillRect.minX + 14.0, y: pillRect.midY)
        ctx.setFillColor(UIColor(red: 34/255, green: 197/255, blue: 94/255, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: discCenter.x - discR, y: discCenter.y - discR, width: discR * 2, height: discR * 2))
        ctx.setStrokeColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.90).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: discCenter.x - 5.2, y: discCenter.y - 5.2, width: 10.4, height: 10.4))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: discCenter.x - 4.8, y: discCenter.y))
        ctx.addLine(to: CGPoint(x: discCenter.x + 4.8, y: discCenter.y))
        ctx.move(to: discCenter)
        ctx.addLine(to: CGPoint(x: discCenter.x, y: discCenter.y + 4.8))
        ctx.strokePath()

        let textX = discCenter.x + discR + 8.0
        (statusText as NSString).draw(at: CGPoint(x: textX, y: pillRect.midY - tSz.height * 0.5), withAttributes: textAttrs)

        // Vertical divider + hardware ANE/GPU chip pill
        let divX = textX + tSz.width + 7.0
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: divX, y: pillRect.minY + 7))
        ctx.addLine(to: CGPoint(x: divX, y: pillRect.maxY - 7))
        ctx.strokePath()

        let chipRect = CGRect(x: divX + 6.0, y: pillRect.midY - 8.5, width: hSz.width + 10.0, height: 17.0)
        ctx.setFillColor(UIColor(red: 38/255, green: 45/255, blue: 58/255, alpha: 0.95).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: chipRect, cornerRadius: 5.0).cgPath)
        ctx.fillPath()
        (hwTag as NSString).draw(at: CGPoint(x: chipRect.minX + 5.0, y: chipRect.midY - hSz.height * 0.5), withAttributes: tagAttrs)
        ctx.restoreGState()
    }

    /// Signature xADAS Upcoming QCVN Speed Limit / Camera Preview Badge (`60` roundel + `50m` amber distance tag!)
    private func drawXAdasUpcomingQcvnPreview(
        ctx: CGContext,
        center: CGPoint,
        speedLimit: Int,
        distanceMeters: Int,
        isCamera: Bool
    ) {
        let r: CGFloat = 19.5
        let discRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6.0, color: UIColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: discRect)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        ctx.setStrokeColor(UIColor(red: 225/255, green: 29/255, blue: 36/255, alpha: 1.0).cgColor)
        ctx.setLineWidth(4.2)
        ctx.strokeEllipse(in: discRect.insetBy(dx: 2.1, dy: 2.1))

        let spdTxt = (isCamera ? "CAM" : "\(speedLimit)") as NSString
        let spdFont = UIFont.monospacedDigitSystemFont(ofSize: isCamera ? 10.5 : (speedLimit >= 100 ? 12.5 : 14.5), weight: .black)
        let spdAttrs: [NSAttributedString.Key: Any] = [.font: spdFont, .foregroundColor: UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1)]
        let sSz = spdTxt.size(withAttributes: spdAttrs)
        spdTxt.draw(at: CGPoint(x: center.x - sSz.width * 0.5, y: center.y - sSz.height * 0.5), withAttributes: spdAttrs)

        // Orange xADAS distance tag pill docked right under the QCVN speed circle (`50m`)
        let distTxt = "\(distanceMeters)m" as NSString
        let dFont = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .heavy)
        let dAttrs: [NSAttributedString.Key: Any] = [.font: dFont, .foregroundColor: UIColor.white]
        let dSz = distTxt.size(withAttributes: dAttrs)
        let tagW = max(36.0, dSz.width + 12.0)
        let tagH: CGFloat = 17.0
        let tagRect = CGRect(x: center.x - tagW * 0.5, y: discRect.maxY - 3.0, width: tagW, height: tagH)

        ctx.setFillColor(UIColor(red: 234/255, green: 138/255, blue: 12/255, alpha: 0.98).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: tagRect, cornerRadius: 5.5).cgPath)
        ctx.fillPath()
        distTxt.draw(at: CGPoint(x: center.x - dSz.width * 0.5, y: tagRect.midY - dSz.height * 0.5), withAttributes: dAttrs)

        ctx.restoreGState()
    }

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
        let fade = uniformPaintFade(cam: cam, atZ: cwZ)
        guard fade > 0.06 else { return }

        let baseWhite = unifiedTrafficWhite(isDark: isDark)
        let paintWhite = baseWhite.withAlphaComponent(baseWhite.cgColor.alpha * fade)
        let baseYellow = unifiedTrafficYellow()
        let speedBarYellow = baseYellow.withAlphaComponent(baseYellow.cgColor.alpha * fade)

        ctx.saveGState()

        // 1. Zebra Crosswalk Stripes (QCVN 7.6 — unified traffic white)
        let cwNearZ = max(cam.nearZ, cwZ - 1.9)
        let cwFarZ = min(cam.farZ - 2.0, cwZ + 1.9)
        if cwFarZ > cwNearZ + 0.3 {
            let leftSpanXM = forwardLeftXM - medianGapM - CGFloat(opposingLanes) * cam.laneWidthM + 0.28
            let rightSpanXM = forwardRightXM - 0.28
            ctx.setFillColor(paintWhite.cgColor)
            var x = leftSpanXM
            while x + 0.44 <= rightSpanXM {
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: x, x1Near: x + 0.46, zNear: cwNearZ, x0Far: x, x1Far: x + 0.46, zFar: cwFarZ)
                x += 0.92
            }
        }

        // 2. Solid White Stop Bar (Vạch dừng xe 7.1 — unified traffic white, zero overlapping double-fill!)
        let stopNearZ = cwZ - 4.75
        let stopFarZ = cwZ - 4.20
        if stopNearZ >= cam.nearZ {
            ctx.setFillColor(paintWhite.cgColor)
            drawGroundQuad(
                ctx: ctx,
                cam: cam,
                x0Near: forwardLeftXM + 0.12,
                x1Near: forwardRightXM - 0.12,
                zNear: stopNearZ,
                x0Far: forwardLeftXM + 0.12,
                x1Far: forwardRightXM - 0.12,
                zFar: stopFarZ
            )
        }

        // 3. Yellow Transverse Speed-Reduction Bars (unified QCVN yellow, strictly between stop bar & diamond)
        if isRedLightOrStop {
            ctx.setFillColor(speedBarYellow.cgColor)
            for backM in [CGFloat(7.6), CGFloat(9.8), CGFloat(12.0)] {
                let bz0 = cwZ - backM - 0.15
                let bz1 = cwZ - backM + 0.15
                guard bz0 >= cam.nearZ && bz1 < cam.farZ else { continue }
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: forwardLeftXM + 0.26, x1Near: forwardRightXM - 0.26, zNear: bz0, x0Far: forwardLeftXM + 0.26, x1Far: forwardRightXM - 0.26, zFar: bz1)
            }
        }

        // 4. QCVN 7.8 Pedestrian Warning Hollow Diamonds (`◊` — even-odd filled 3D ground polygon in identical unified white!)
        let diaZ = cwZ - 16.8
        if diaZ >= cam.nearZ + 2.0 && diaZ <= 80.0 && !isRedLightOrStop {
            ctx.setFillColor(paintWhite.cgColor)
            for laneIdx in 0..<laneCount {
                let lx = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let ring = CGMutablePath()
                ring.move(to: cam.project(xM: lx, zM: diaZ + 1.65))
                ring.addLine(to: cam.project(xM: lx + 0.56, zM: diaZ))
                ring.addLine(to: cam.project(xM: lx, zM: diaZ - 1.65))
                ring.addLine(to: cam.project(xM: lx - 0.56, zM: diaZ))
                ring.closeSubpath()

                ring.move(to: cam.project(xM: lx, zM: diaZ + 1.05))
                ring.addLine(to: cam.project(xM: lx + 0.34, zM: diaZ))
                ring.addLine(to: cam.project(xM: lx, zM: diaZ - 1.05))
                ring.addLine(to: cam.project(xM: lx - 0.34, zM: diaZ))
                ring.closeSubpath()

                ctx.addPath(ring)
                ctx.fillPath(using: .evenOdd)
            }
        }

        ctx.restoreGState()
    }

    // MARK: - 3D Sidewalk Street Name (Strictly Outside Curb — 100% Guaranteed Never Overlaps Traffic Lanes!)
    private func draw3DRoadsideStreetName(
        ctx: CGContext,
        cam: Adas3DCamera,
        rawRoadName: String,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        preferRightSide: Bool,
        branches: [AdasSideBranch],
        isDark: Bool
    ) {
        let displayRoad = rawRoadName.count > 26 ? String(rawRoadName.prefix(25)) + "…" : rawRoadName
        // Try preferred outer sidewalk first (1.90m outside the outer curb!), falling back to opposite sidewalk if tighter onscreen
        var chosenSide: Int = preferRightSide ? 1 : -1
        var chosenStartZ: CGFloat? = nil

        for candidateSide in [preferRightSide ? 1 : -1, preferRightSide ? -1 : 1] {
            let textXM = (candidateSide > 0) ? (roadRightXM + 1.90) : (roadLeftXM - 1.90)
            let curbXM = (candidateSide > 0) ? roadRightXM : roadLeftXM
            // Find closest Z (11m..38m) where sidewalk text X sits comfortably onscreen & at least 14pt outside curb!
            var zProbe: CGFloat = 11.0
            while zProbe <= 38.0 {
                let pt = cam.project(xM: textXM, zM: zProbe)
                let curbPt = cam.project(xM: curbXM, zM: zProbe)
                let clearOfScreenEdge = (pt.x >= 22.0 && pt.x <= cam.width - 22.0)
                let clearOfCurb = (candidateSide > 0) ? (pt.x >= curbPt.x + 12.0) : (pt.x <= curbPt.x - 12.0)
                let blockedByBranch = branches.contains {
                    ($0.side == 0 || $0.side == candidateSide) && abs(zProbe - $0.distM) < ($0.widthM * 0.7 + 4.0)
                }
                if clearOfScreenEdge && clearOfCurb && !blockedByBranch {
                    chosenSide = candidateSide
                    chosenStartZ = zProbe
                    break
                }
                zProbe += 1.5
            }
            if chosenStartZ != nil { break }
        }

        guard let zStart = chosenStartZ else { return }
        let textXM = (chosenSide > 0) ? (roadRightXM + 1.90) : (roadLeftXM - 1.90)
        let curbXM = (chosenSide > 0) ? roadRightXM : roadLeftXM

        let baseFont = roadNameBaseFont
        let chars = Array(displayRoad)
        let baseWidths: [CGFloat] = chars.map { ch in
            let s = String(ch) as NSString
            return max(3.6, s.size(withAttributes: [.font: baseFont]).width + 0.6)
        }

        let baseTextColor = isDark
            ? UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.86)
            : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.84)
        let haloColor = isDark
            ? UIColor.black.withAlphaComponent(0.70)
            : UIColor.white.withAlphaComponent(0.85)

        let refPpm = max(8.0, cam.pxPerMeter(atZ: zStart))
        var curZ = zStart
        for (idx, ch) in chars.enumerated() {
            if curZ > 64.0 { break }
            let hitBranch = branches.contains {
                ($0.side == 0 || $0.side == chosenSide) && abs(curZ - $0.distM) < ($0.widthM * 0.65 + 2.0)
            }
            if hitBranch { break }

            let ppm = cam.pxPerMeter(atZ: curZ)
            let charScale = max(0.50, min(1.08, (ppm / refPpm) * 0.92))
            let advMeters = max(0.32, (baseWidths[idx] * charScale) / max(3.5, ppm) * 1.18)
            let charZ = curZ + advMeters * 0.5

            let pCenter = cam.project(xM: textXM, zM: charZ)
            let pCurb = cam.project(xM: curbXM, zM: charZ)
            let strictlyOutsideCurb = (chosenSide > 0) ? (pCenter.x >= pCurb.x + 10.0) : (pCenter.x <= pCurb.x - 10.0)
            if pCenter.x >= 12.0 && pCenter.x <= cam.width - 12.0 && strictlyOutsideCurb {
                let pBehind = cam.project(xM: textXM, zM: max(cam.nearZ, charZ - 0.6))
                let pAhead = cam.project(xM: textXM, zM: charZ + 0.6)
                let rayAngle = atan2(pAhead.y - pBehind.y, pAhead.x - pBehind.x)

                let fade = cam.distanceFade(atZ: charZ, fadeStartZ: 44.0)
                let sh = NSShadow()
                sh.shadowColor = haloColor.withAlphaComponent(fade)
                sh.shadowBlurRadius = 2.5
                sh.shadowOffset = CGSize(width: 0, height: 1)

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: baseFont,
                    .foregroundColor: baseTextColor.withAlphaComponent(0.84 * fade),
                    .shadow: sh
                ]
                let s = String(ch) as NSString
                let sz = s.size(withAttributes: attrs)

                ctx.saveGState()
                ctx.translateBy(x: pCenter.x, y: pCenter.y)
                ctx.rotate(by: rayAngle)
                ctx.scaleBy(x: charScale * 0.92, y: charScale * 0.74)
                s.draw(at: CGPoint(x: -sz.width * 0.5, y: -sz.height * 0.5), withAttributes: attrs)
                ctx.restoreGState()
            }
            curZ += advMeters
        }
    }

    // MARK: - Lifelike 3D Tunnel Interior, Tunnel Portal & Crossing Concrete Overpass Flyover
    private func draw3DTunnelInterior(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        isDark: Bool
    ) {
        ctx.saveGState()
        let wallH: CGFloat = 4.95
        let dadoH: CGFloat = 2.35
        let zMax: CGFloat = 135.0

        // 1. Concrete Upper Vault Walls + Ceramic Lower Dado Panels (Left & Right)
        let upperWallCol = UIColor(red: 28/255, green: 36/255, blue: 48/255, alpha: 0.98)
        let ceramicCol = UIColor(red: 176/255, green: 186/255, blue: 198/255, alpha: 0.92)
        let ceilingCol = UIColor(red: 16/255, green: 22/255, blue: 32/255, alpha: 0.98)

        for side in [-1, 1] {
            let wx = (side < 0) ? roadLeftXM : roadRightXM
            let steps = 22
            // Lower ceramic cladding (`0 .. dadoH`)
            let dadoPath = UIBezierPath()
            for s in 0...steps {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                let pt = cam.project(xM: wx, heightM: 0, zM: z)
                if s == 0 { dadoPath.move(to: pt) } else { dadoPath.addLine(to: pt) }
            }
            for s in stride(from: steps, through: 0, by: -1) {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                dadoPath.addLine(to: cam.project(xM: wx, heightM: dadoH, zM: z))
            }
            dadoPath.close()
            ctx.setFillColor(ceramicCol.cgColor)
            ctx.addPath(dadoPath.cgPath)
            ctx.fillPath()

            // Upper acoustic concrete wall (`dadoH .. wallH`)
            let upPath = UIBezierPath()
            for s in 0...steps {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                let pt = cam.project(xM: wx, heightM: dadoH, zM: z)
                if s == 0 { upPath.move(to: pt) } else { upPath.addLine(to: pt) }
            }
            for s in stride(from: steps, through: 0, by: -1) {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                upPath.addLine(to: cam.project(xM: wx, heightM: wallH, zM: z))
            }
            upPath.close()
            ctx.setFillColor(upperWallCol.cgColor)
            ctx.addPath(upPath.cgPath)
            ctx.fillPath()

            // Red/Amber Reflective Tunnel Safety Waist Stripe at `y = 1.05m`
            let stripePath = UIBezierPath()
            for s in 0...steps {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                let pt = cam.project(xM: wx, heightM: 1.02, zM: z)
                if s == 0 { stripePath.move(to: pt) } else { stripePath.addLine(to: pt) }
            }
            for s in stride(from: steps, through: 0, by: -1) {
                let z = cam.nearZ + (zMax - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                stripePath.addLine(to: cam.project(xM: wx, heightM: 1.18, zM: z))
            }
            stripePath.close()
            ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.90).cgColor)
            ctx.addPath(stripePath.cgPath)
            ctx.fillPath()
        }

        // 2. 3D Overhead Concrete Tunnel Ceiling Slab (`height = 4.95m`)
        let roofPath = build3DRibbonPath(cam: cam, leftXM: roadLeftXM, rightXM: roadRightXM, zStart: cam.nearZ, zEnd: zMax, heightM: wallH, steps: 22)
        ctx.setFillColor(ceilingCol.cgColor)
        ctx.addPath(roofPath.cgPath)
        ctx.fillPath()

        // Fill sky region above tunnel ceiling near camera so roof feels solid wall-to-wall
        let nearCeilY = min(cam.project(xM: roadLeftXM, heightM: wallH, zM: cam.nearZ).y, cam.project(xM: roadRightXM, heightM: wallH, zM: cam.nearZ).y)
        if nearCeilY > 0 {
            ctx.setFillColor(ceilingCol.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: cam.width, height: max(0, nearCeilY + 2)))
        }

        // 3. Scrolling Dual-Row 3D Recessed Linear LED Tunnel Ceiling Luminaires (every 9.0m!)
        let ledPeriod: CGFloat = 9.0
        let lOff = worldScrollMeters.truncatingRemainder(dividingBy: ledPeriod)
        var lz = ledPeriod - lOff
        while lz < 120.0 {
            if lz >= cam.nearZ && lz + 2.8 <= zMax {
                let fade = cam.distanceFade(atZ: lz, fadeStartZ: 75.0)
                for lx in [roadLeftXM + 1.15, roadRightXM - 1.15] {
                    ctx.setFillColor(UIColor(red: 255/255, green: 247/255, blue: 214/255, alpha: 0.96 * fade).cgColor)
                    drawGroundQuad(ctx: ctx, cam: cam, x0Near: lx - 0.16, x1Near: lx + 0.16, zNear: lz, x0Far: lx - 0.16, x1Far: lx + 0.16, zFar: lz + 2.6, heightM: wallH - 0.04)

                    let midPt = cam.project(xM: lx, heightM: wallH - 0.05, zM: lz + 1.3)
                    let r = max(4.0, cam.pxPerMeter(atZ: lz + 1.3) * 0.85)
                    ctx.saveGState()
                    ctx.setBlendMode(.screen)
                    let cols: [CGColor] = [
                        UIColor(red: 253/255, green: 224/255, blue: 71/255, alpha: 0.36 * fade).cgColor,
                        UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.0).cgColor
                    ]
                    if let g = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 1]) {
                        ctx.drawRadialGradient(g, startCenter: midPt, startRadius: 0.5, endCenter: midPt, endRadius: r, options: [])
                    }
                    ctx.restoreGState()
                }
            }
            lz += ledPeriod
        }

        // Far tunnel bore dark vanishing portal frame
        let farL0 = cam.project(xM: roadLeftXM, heightM: 0, zM: zMax)
        let farR0 = cam.project(xM: roadRightXM, heightM: 0, zM: zMax)
        let farR1 = cam.project(xM: roadRightXM, heightM: wallH, zM: zMax)
        let farL1 = cam.project(xM: roadLeftXM, heightM: wallH, zM: zMax)
        ctx.setFillColor(UIColor(red: 8/255, green: 12/255, blue: 20/255, alpha: 0.96).cgColor)
        ctx.beginPath()
        ctx.move(to: farL0); ctx.addLine(to: farR0); ctx.addLine(to: farR1); ctx.addLine(to: farL1); ctx.closePath()
        ctx.fillPath()

        ctx.restoreGState()
    }

    /// Lifelike 3D Concrete Tunnel / Underpass Portal Ahead (Hầm chui 3D: tường chắn dốc + cổng hầm bê tông + đèn trần trong hầm)
    private func draw3DTunnelPortalStructure(
        ctx: CGContext,
        cam: Adas3DCamera,
        portalZ: CGFloat,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        roadName: String,
        isDark: Bool
    ) {
        let fade = cam.distanceFade(atZ: portalZ, fadeStartZ: 88.0)
        guard fade > 0.06 else { return }

        ctx.saveGState()
        let boreH: CGFloat = 4.90
        let headwallH: CGFloat = 6.65
        let headwallOuterLeft = roadLeftXM - 3.6
        let headwallOuterRight = roadRightXM + 3.6

        let concreteFront = isDark
            ? UIColor(red: 68/255, green: 82/255, blue: 104/255, alpha: 0.98 * fade)
            : UIColor(red: 198/255, green: 207/255, blue: 219/255, alpha: 0.98 * fade)
        let concreteSide = isDark
            ? UIColor(red: 46/255, green: 58/255, blue: 76/255, alpha: 0.98 * fade)
            : UIColor(red: 158/255, green: 170/255, blue: 184/255, alpha: 0.98 * fade)

        // 1. Sloped 3D Concrete Retaining Approach Walls rising from `portalZ - 24m` up to `portalZ`
        let rampStartZ = max(cam.nearZ, portalZ - 24.0)
        if portalZ > rampStartZ + 1.5 {
            for side in [-1, 1] {
                let wx = (side < 0) ? roadLeftXM : roadRightXM
                let b0 = cam.project(xM: wx, heightM: 0, zM: rampStartZ)
                let b1 = cam.project(xM: wx, heightM: 0, zM: portalZ)
                let t1 = cam.project(xM: wx, heightM: boreH, zM: portalZ)
                let t0 = cam.project(xM: wx, heightM: 0.65, zM: rampStartZ)
                ctx.setFillColor(concreteSide.cgColor)
                ctx.beginPath()
                ctx.move(to: b0); ctx.addLine(to: b1); ctx.addLine(to: t1); ctx.addLine(to: t0); ctx.closePath()
                ctx.fillPath()
            }
        }

        // 2. Dark Recessed Tunnel Bore Interior behind `portalZ` + warm glowing ceiling LED dots inside!
        let boreBL = cam.project(xM: roadLeftXM, heightM: 0, zM: portalZ)
        let boreBR = cam.project(xM: roadRightXM, heightM: 0, zM: portalZ)
        let boreTR = cam.project(xM: roadRightXM, heightM: boreH, zM: portalZ)
        let boreTL = cam.project(xM: roadLeftXM, heightM: boreH, zM: portalZ)
        ctx.setFillColor(UIColor(red: 10/255, green: 15/255, blue: 24/255, alpha: 0.96 * fade).cgColor)
        ctx.beginPath()
        ctx.move(to: boreBL); ctx.addLine(to: boreBR); ctx.addLine(to: boreTR); ctx.addLine(to: boreTL); ctx.closePath()
        ctx.fillPath()

        // Inner tunnel perspective ceiling lights visible inside the portal mouth
        for step in 1...4 {
            let iz = portalZ + CGFloat(step) * 8.0
            guard iz < cam.farZ else { continue }
            for lx in [roadLeftXM + 1.1, roadRightXM - 1.1] {
                let lp = cam.project(xM: lx, heightM: boreH - 0.15, zM: iz)
                let r = max(1.5, cam.pxPerMeter(atZ: iz) * 0.25)
                ctx.setFillColor(UIColor(red: 253/255, green: 224/255, blue: 71/255, alpha: 0.88 * fade).cgColor)
                ctx.fillEllipse(in: CGRect(x: lp.x - r, y: lp.y - r * 0.5, width: r * 2, height: r))
            }
        }

        // 3. Monumental 3D Concrete Tunnel Portal Headwall Frame (Left Pier + Right Pier + Overhead Lintel Beam)
        let hwBL = cam.project(xM: headwallOuterLeft, heightM: 0, zM: portalZ)
        let hwBR = cam.project(xM: headwallOuterRight, heightM: 0, zM: portalZ)
        let hwTR = cam.project(xM: headwallOuterRight, heightM: headwallH, zM: portalZ)
        let hwTL = cam.project(xM: headwallOuterLeft, heightM: headwallH, zM: portalZ)

        let portalFrame = CGMutablePath()
        portalFrame.move(to: hwBL); portalFrame.addLine(to: hwBR); portalFrame.addLine(to: hwTR); portalFrame.addLine(to: hwTL); portalFrame.closeSubpath()
        portalFrame.move(to: boreBL); portalFrame.addLine(to: boreBR); portalFrame.addLine(to: boreTR); portalFrame.addLine(to: boreTL); portalFrame.closeSubpath()
        ctx.setFillColor(concreteFront.cgColor)
        ctx.addPath(portalFrame)
        ctx.fillPath(using: .evenOdd)

        // Crisp 3D Coping Ledge at top of portal headwall + black/yellow QCVN hazard jamb markers
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.35 * fade).cgColor)
        ctx.setLineWidth(1.4)
        ctx.move(to: hwTL); ctx.addLine(to: hwTR)
        ctx.move(to: boreTL); ctx.addLine(to: boreTR)
        ctx.strokePath()

        let jambYellow = unifiedTrafficYellow().withAlphaComponent(0.95 * fade)
        for side in [-1, 1] {
            let jx0 = (side < 0) ? (roadLeftXM - 0.45) : roadRightXM
            let jx1 = (side < 0) ? roadLeftXM : (roadRightXM + 0.45)
            let jb0 = cam.project(xM: jx0, heightM: 0.2, zM: portalZ)
            let jb1 = cam.project(xM: jx1, heightM: 0.2, zM: portalZ)
            let jt1 = cam.project(xM: jx1, heightM: 2.2, zM: portalZ)
            let jt0 = cam.project(xM: jx0, heightM: 2.2, zM: portalZ)
            ctx.setFillColor(jambYellow.cgColor)
            ctx.beginPath()
            ctx.move(to: jb0); ctx.addLine(to: jb1); ctx.addLine(to: jt1); ctx.addLine(to: jt0); ctx.closePath()
            ctx.fillPath()
        }

        // Vietnamese Blue Tunnel Name Sign Board centered on portal lintel (`HẦM CHUI`)
        let ppm = cam.pxPerMeter(atZ: portalZ)
        if ppm >= 1.8 {
            let signCenter = cam.project(xM: (roadLeftXM + roadRightXM) * 0.5, heightM: (boreH + headwallH) * 0.5, zM: portalZ)
            let boardW = max(56.0, min(170.0, abs(boreTR.x - boreTL.x) * 0.58))
            let boardH = max(14.0, min(28.0, abs(hwTL.y - boreTL.y) * 0.64))
            let boardRect = CGRect(x: signCenter.x - boardW * 0.5, y: signCenter.y - boardH * 0.5, width: boardW, height: boardH)
            ctx.setFillColor(UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 0.96 * fade).cgColor)
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92 * fade).cgColor)
            ctx.setLineWidth(1.2)
            ctx.addPath(UIBezierPath(roundedRect: boardRect, cornerRadius: 3.0).cgPath)
            ctx.drawPath(using: .fillStroke)

            let title = roadName.lowercased().contains("hầm") ? roadName.uppercased() : "HẦM CHUI • 4.5M"
            let font = UIFont.systemFont(ofSize: max(7.5, min(11.5, boardH * 0.50)), weight: .bold)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            pStyle.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(fade), .paragraphStyle: pStyle]
            let sz = (title as NSString).size(withAttributes: attrs)
            (title as NSString).draw(in: CGRect(x: boardRect.minX + 4, y: boardRect.midY - sz.height * 0.5, width: boardRect.width - 8, height: sz.height), withAttributes: attrs)
        }

        ctx.restoreGState()
    }

    /// Lifelike 3D Crossing Concrete Overpass Flyover Ahead (Cầu vượt bắc ngang 3D: trụ cầu bê tông, xà mũ, dầm hộp, lan can & biển 4.5m)
    private func draw3DCrossingOverpassStructure(
        ctx: CGContext,
        cam: Adas3DCamera,
        overpassZ: CGFloat,
        deckWidthM: CGFloat,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        isDark: Bool
    ) {
        let fade = cam.distanceFade(atZ: overpassZ, fadeStartZ: 92.0)
        guard fade > 0.06 else { return }

        let zNear = max(cam.nearZ + 0.8, overpassZ - deckWidthM * 0.5)
        let zFar = min(cam.farZ - 2.0, overpassZ + deckWidthM * 0.5)
        guard zFar > zNear + 1.0 else { return }

        ctx.saveGState()
        let soffitH: CGFloat = 4.90
        let girderTopH: CGFloat = 6.05
        let parapetTopH: CGFloat = 6.82
        let spanLeftXM: CGFloat = roadLeftXM - 44.0
        let spanRightXM: CGFloat = roadRightXM + 44.0

        let pierCol = isDark
            ? UIColor(red: 52/255, green: 65/255, blue: 84/255, alpha: 0.98 * fade)
            : UIColor(red: 158/255, green: 170/255, blue: 184/255, alpha: 0.98 * fade)
        let pierShadeCol = isDark
            ? UIColor(red: 34/255, green: 44/255, blue: 60/255, alpha: 0.98 * fade)
            : UIColor(red: 124/255, green: 136/255, blue: 152/255, alpha: 0.98 * fade)
        let soffitCol = isDark
            ? UIColor(red: 24/255, green: 32/255, blue: 46/255, alpha: 0.98 * fade)
            : UIColor(red: 108/255, green: 120/255, blue: 136/255, alpha: 0.98 * fade)
        let fasciaCol = isDark
            ? UIColor(red: 68/255, green: 84/255, blue: 108/255, alpha: 0.98 * fade)
            : UIColor(red: 212/255, green: 220/255, blue: 230/255, alpha: 0.98 * fade)
        let parapetCol = isDark
            ? UIColor(red: 86/255, green: 104/255, blue: 130/255, alpha: 0.98 * fade)
            : UIColor(red: 232/255, green: 238/255, blue: 245/255, alpha: 0.98 * fade)

        // 1. Twin 3D Reinforced Concrete Bridge Piers + Flared Hammerhead Pier Caps outside Left & Right Curbs!
        for side in [-1, 1] {
            let pierCenterX = (side < 0) ? (roadLeftXM - 2.35) : (roadRightXM + 2.35)
            let pZ = (zNear + zFar) * 0.5
            let bL = cam.project(xM: pierCenterX - 0.65, heightM: 0, zM: pZ)
            let bR = cam.project(xM: pierCenterX + 0.65, heightM: 0, zM: pZ)
            let tR = cam.project(xM: pierCenterX + 0.65, heightM: soffitH - 0.55, zM: pZ)
            let tL = cam.project(xM: pierCenterX - 0.65, heightM: soffitH - 0.55, zM: pZ)

            // Contact ground shadow
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.32 * fade).cgColor)
            let shW = abs(bR.x - bL.x) * 1.8
            ctx.fillEllipse(in: CGRect(x: (bL.x + bR.x) * 0.5 - shW * 0.5, y: bL.y - shW * 0.16, width: shW, height: shW * 0.32))

            // Pier column front + 3D shaded half
            ctx.setFillColor(pierCol.cgColor)
            ctx.beginPath()
            ctx.move(to: bL); ctx.addLine(to: bR); ctx.addLine(to: tR); ctx.addLine(to: tL); ctx.closePath()
            ctx.fillPath()

            let midTop = CGPoint(x: (tL.x + tR.x) * 0.5, y: tL.y)
            let midBot = CGPoint(x: (bL.x + bR.x) * 0.5, y: bL.y)
            ctx.setFillColor(pierShadeCol.cgColor)
            ctx.beginPath()
            ctx.move(to: midBot); ctx.addLine(to: bR); ctx.addLine(to: tR); ctx.addLine(to: midTop); ctx.closePath()
            ctx.fillPath()

            // Flared Hammerhead Pier Cap (`xà mũ trụ cầu`) supporting the box girder
            let cBL = cam.project(xM: pierCenterX - 0.72, heightM: soffitH - 0.55, zM: pZ)
            let cBR = cam.project(xM: pierCenterX + 0.72, heightM: soffitH - 0.55, zM: pZ)
            let cTR = cam.project(xM: pierCenterX + 1.55, heightM: soffitH, zM: pZ)
            let cTL = cam.project(xM: pierCenterX - 1.55, heightM: soffitH, zM: pZ)
            ctx.setFillColor(pierShadeCol.cgColor)
            ctx.beginPath()
            ctx.move(to: cBL); ctx.addLine(to: cBR); ctx.addLine(to: cTR); ctx.addLine(to: cTL); ctx.closePath()
            ctx.fillPath()
        }

        // 2. 3D Concrete Box-Girder Underside Soffit (`gầm cầu 3D` spanning from `zNear` to `zFar` at `y = soffitH`)
        ctx.setFillColor(soffitCol.cgColor)
        drawGroundQuad(ctx: ctx, cam: cam, x0Near: spanLeftXM, x1Near: spanRightXM, zNear: zNear, x0Far: spanLeftXM, x1Far: spanRightXM, zFar: zFar, heightM: soffitH)

        // 3. Front Concrete Box-Girder Fascia Beam (`y = soffitH .. girderTopH` at `zNear`)
        let gBL = cam.project(xM: spanLeftXM, heightM: soffitH, zM: zNear)
        let gBR = cam.project(xM: spanRightXM, heightM: soffitH, zM: zNear)
        let gTR = cam.project(xM: spanRightXM, heightM: girderTopH, zM: zNear)
        let gTL = cam.project(xM: spanLeftXM, heightM: girderTopH, zM: zNear)
        ctx.setFillColor(fasciaCol.cgColor)
        ctx.beginPath()
        ctx.move(to: gBL); ctx.addLine(to: gBR); ctx.addLine(to: gTR); ctx.addLine(to: gTL); ctx.closePath()
        ctx.fillPath()

        // 4. Elevated Concrete Bridge Parapet Wall (`y = girderTopH .. parapetTopH`) + Galvanized Steel Top Handrail
        let pTR = cam.project(xM: spanRightXM, heightM: parapetTopH, zM: zNear)
        let pTL = cam.project(xM: spanLeftXM, heightM: parapetTopH, zM: zNear)
        ctx.setFillColor(parapetCol.cgColor)
        ctx.beginPath()
        ctx.move(to: gTL); ctx.addLine(to: gTR); ctx.addLine(to: pTR); ctx.addLine(to: pTL); ctx.closePath()
        ctx.fillPath()

        // Horizontal shadow seam between box girder & parapet + top steel safety railing posts
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.28 * fade).cgColor)
        ctx.setLineWidth(1.2)
        ctx.move(to: gTL); ctx.addLine(to: gTR)
        ctx.strokePath()

        let railY0 = cam.project(xM: spanLeftXM, heightM: parapetTopH + 0.32, zM: zNear)
        let railY1 = cam.project(xM: spanRightXM, heightM: parapetTopH + 0.32, zM: zNear)
        ctx.setStrokeColor(UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.85 * fade).cgColor)
        ctx.setLineWidth(1.3)
        ctx.move(to: railY0); ctx.addLine(to: railY1)
        var postX: CGFloat = -28.0
        while postX <= 28.0 {
            let pb = cam.project(xM: postX, heightM: parapetTopH, zM: zNear)
            let pt = cam.project(xM: postX, heightM: parapetTopH + 0.32, zM: zNear)
            ctx.move(to: pb); ctx.addLine(to: pt)
            postX += 3.5
        }
        ctx.strokePath()

        // 5. QCVN P.118 Vertical Clearance Sign (`4.5m` red-rimmed roundel) mounted center-span on the girder fascia
        let ppm = cam.pxPerMeter(atZ: zNear)
        if ppm >= 2.2 {
            let sc = cam.project(xM: (roadLeftXM + roadRightXM) * 0.5, heightM: (soffitH + girderTopH) * 0.52, zM: zNear)
            let r = max(7.5, min(16.0, ppm * 0.52))
            let sRect = CGRect(x: sc.x - r, y: sc.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(UIColor.white.withAlphaComponent(fade).cgColor)
            ctx.fillEllipse(in: sRect)
            ctx.setStrokeColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: fade).cgColor)
            ctx.setLineWidth(max(2.0, r * 0.24))
            ctx.strokeEllipse(in: sRect.insetBy(dx: r * 0.12, dy: r * 0.12))
            let txt = "4.5m" as NSString
            let f = UIFont.monospacedDigitSystemFont(ofSize: max(6.5, r * 0.62), weight: .black)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.black.withAlphaComponent(fade)]
            let sz = txt.size(withAttributes: attrs)
            txt.draw(at: CGPoint(x: sc.x - sz.width * 0.5, y: sc.y - sz.height * 0.5), withAttributes: attrs)
        }

        ctx.restoreGState()
    }

    // MARK: - Lifelike 3D Space-Truss Steel Overhead Gantry (Giá long môn kết cấu giàn thép không gian 3D chuẩn QCVN)
    private func drawRealistic3DGantry(
        ctx: CGContext,
        cam: Adas3DCamera,
        gantryZ: CGFloat,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        laneCount: Int,
        turnLanes: [String],
        speedLimitKmh: Int,
        roadName: String,
        detectedBoards: [DetectedGantrySign],
        isExpressway: Bool,
        hasEnforcementCameras: Bool,
        isRedLightCam: Bool,
        isDark: Bool
    ) {
        guard gantryZ >= cam.nearZ + 1.2 && gantryZ <= 132.0 else { return }
        let fade = cam.distanceFade(atZ: gantryZ, fadeStartZ: 88.0)
        guard fade > 0.06 else { return }

        ctx.saveGState()
        let leftColX = roadLeftXM - 0.85
        let rightColX = roadRightXM + 0.85
        let plinthH: CGFloat = 0.62
        let lowerChordH: CGFloat = 5.25
        let upperChordH: CGFloat = 6.12
        let trussDepthZ: CGFloat = 0.72
        let zBack = gantryZ + trussDepthZ

        let concretePlinthCol = isDark
            ? UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 0.96 * fade)
            : UIColor(red: 186/255, green: 198/255, blue: 212/255, alpha: 0.98 * fade)
        let steelFrontCol = isDark
            ? UIColor(red: 128/255, green: 144/255, blue: 166/255, alpha: 0.96 * fade)
            : UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.98 * fade)
        let steelDarkCol = isDark
            ? UIColor(red: 64/255, green: 78/255, blue: 98/255, alpha: 0.94 * fade)
            : UIColor(red: 96/255, green: 112/255, blue: 132/255, alpha: 0.95 * fade)

        let ppm = cam.pxPerMeter(atZ: gantryZ)

        // 1. Concrete Foundation Pedestals + Twin 3D Box-Section Galvanized Steel Columns (Left & Right)
        for side in [-1, 1] {
            let cx = (side < 0) ? leftColX : rightColX
            // Contact shadow
            let groundPt = cam.project(xM: cx, heightM: 0, zM: gantryZ)
            let shR = max(4.0, ppm * 0.65)
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.28 * fade).cgColor)
            ctx.fillEllipse(in: CGRect(x: groundPt.x - shR, y: groundPt.y - shR * 0.25, width: shR * 2, height: shR * 0.5))

            // Concrete plinth (`0 .. 0.62m`)
            let pBL = cam.project(xM: cx - 0.34, heightM: 0, zM: gantryZ)
            let pBR = cam.project(xM: cx + 0.34, heightM: 0, zM: gantryZ)
            let pTR = cam.project(xM: cx + 0.28, heightM: plinthH, zM: gantryZ)
            let pTL = cam.project(xM: cx - 0.28, heightM: plinthH, zM: gantryZ)
            ctx.setFillColor(concretePlinthCol.cgColor)
            ctx.beginPath()
            ctx.move(to: pBL); ctx.addLine(to: pBR); ctx.addLine(to: pTR); ctx.addLine(to: pTL); ctx.closePath()
            ctx.fillPath()

            // 3D Steel Column rear depth face + front H-flange face (`0.62m .. 6.22m`)
            let colHalfW: CGFloat = 0.20
            let innerEdgeX = (side < 0) ? (cx + colHalfW) : (cx - colHalfW)
            let sB0 = cam.project(xM: innerEdgeX, heightM: plinthH, zM: gantryZ)
            let sB1 = cam.project(xM: innerEdgeX, heightM: plinthH, zM: zBack)
            let sT1 = cam.project(xM: innerEdgeX, heightM: upperChordH + 0.12, zM: zBack)
            let sT0 = cam.project(xM: innerEdgeX, heightM: upperChordH + 0.12, zM: gantryZ)
            ctx.setFillColor(steelDarkCol.cgColor)
            ctx.beginPath()
            ctx.move(to: sB0); ctx.addLine(to: sB1); ctx.addLine(to: sT1); ctx.addLine(to: sT0); ctx.closePath()
            ctx.fillPath()

            let cBL = cam.project(xM: cx - colHalfW, heightM: plinthH, zM: gantryZ)
            let cBR = cam.project(xM: cx + colHalfW, heightM: plinthH, zM: gantryZ)
            let cTR = cam.project(xM: cx + colHalfW, heightM: upperChordH + 0.12, zM: gantryZ)
            let cTL = cam.project(xM: cx - colHalfW, heightM: upperChordH + 0.12, zM: gantryZ)
            ctx.setFillColor(steelFrontCol.cgColor)
            ctx.beginPath()
            ctx.move(to: cBL); ctx.addLine(to: cBR); ctx.addLine(to: cTR); ctx.addLine(to: cTL); ctx.closePath()
            ctx.fillPath()

            // Diagonal corner knee-brace connecting column to lower truss chord
            let braceColPt = cam.project(xM: innerEdgeX, heightM: lowerChordH - 0.85, zM: gantryZ)
            let braceBeamPt = cam.project(xM: innerEdgeX + (side < 0 ? 1.05 : -1.05), heightM: lowerChordH, zM: gantryZ)
            ctx.setStrokeColor(steelDarkCol.cgColor)
            ctx.setLineWidth(max(1.2, ppm * 0.11))
            ctx.move(to: braceColPt); ctx.addLine(to: braceBeamPt); ctx.strokePath()
        }

        // 2. 3D Double-Chord Warren Space-Truss Crossbeam (Rear chords + 3D depth struts + Front chords & diagonal web!)
        let rearBotL = cam.project(xM: leftColX, heightM: lowerChordH + 0.08, zM: zBack)
        let rearBotR = cam.project(xM: rightColX, heightM: lowerChordH + 0.08, zM: zBack)
        let rearTopL = cam.project(xM: leftColX, heightM: upperChordH + 0.05, zM: zBack)
        let rearTopR = cam.project(xM: rightColX, heightM: upperChordH + 0.05, zM: zBack)

        let frontBotL = cam.project(xM: leftColX, heightM: lowerChordH, zM: gantryZ)
        let frontBotR = cam.project(xM: rightColX, heightM: lowerChordH, zM: gantryZ)
        let frontTopL = cam.project(xM: leftColX, heightM: upperChordH, zM: gantryZ)
        let frontTopR = cam.project(xM: rightColX, heightM: upperChordH, zM: gantryZ)

        // Rear chords (darker steel for unmistakable 3D spatial truss depth!)
        ctx.setStrokeColor(steelDarkCol.cgColor)
        ctx.setLineWidth(max(1.1, ppm * 0.10))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: rearBotL); ctx.addLine(to: rearBotR)
        ctx.move(to: rearTopL); ctx.addLine(to: rearTopR)

        let totalSpanM = rightColX - leftColX
        let bayCount = max(6, min(14, Int((totalSpanM / 1.85).rounded())))
        // Rear diagonal truss & front-to-back 3D transverse tie struts
        for b in 0...bayCount {
            let bx = leftColX + totalSpanM * (CGFloat(b) / CGFloat(bayCount))
            let fb = cam.project(xM: bx, heightM: lowerChordH, zM: gantryZ)
            let rb = cam.project(xM: bx, heightM: lowerChordH + 0.08, zM: zBack)
            let ft = cam.project(xM: bx, heightM: upperChordH, zM: gantryZ)
            let rt = cam.project(xM: bx, heightM: upperChordH + 0.05, zM: zBack)
            ctx.move(to: fb); ctx.addLine(to: rb)
            ctx.move(to: ft); ctx.addLine(to: rt)
        }
        ctx.strokePath()

        // Front Warren Truss Chords + Crisscrossing Diagonal Steel Web Members
        ctx.setStrokeColor(steelFrontCol.cgColor)
        ctx.setLineWidth(max(1.2, ppm * 0.10))
        ctx.beginPath()
        for b in 0..<bayCount {
            let x0 = leftColX + totalSpanM * (CGFloat(b) / CGFloat(bayCount))
            let x1 = leftColX + totalSpanM * (CGFloat(b + 1) / CGFloat(bayCount))
            let b0 = cam.project(xM: x0, heightM: lowerChordH, zM: gantryZ)
            let t0 = cam.project(xM: x0, heightM: upperChordH, zM: gantryZ)
            let b1 = cam.project(xM: x1, heightM: lowerChordH, zM: gantryZ)
            let t1 = cam.project(xM: x1, heightM: upperChordH, zM: gantryZ)
            ctx.move(to: b0); ctx.addLine(to: t0)
            if b % 2 == 0 {
                ctx.move(to: b0); ctx.addLine(to: t1)
            } else {
                ctx.move(to: t0); ctx.addLine(to: b1)
            }
        }
        let endB = cam.project(xM: rightColX, heightM: lowerChordH, zM: gantryZ)
        let endT = cam.project(xM: rightColX, heightM: upperChordH, zM: gantryZ)
        ctx.move(to: endB); ctx.addLine(to: endT)
        ctx.strokePath()

        ctx.setLineWidth(max(1.8, ppm * 0.16))
        ctx.beginPath()
        ctx.move(to: frontBotL); ctx.addLine(to: frontBotR)
        ctx.move(to: frontTopL); ctx.addLine(to: frontTopR)
        ctx.strokePath()

        // 3. Authentic QCVN 41:2019 Lane-Aligned Retroreflective Sign Panels (`IE.414` Green / `R.412` Blue)
        if ppm >= 1.35 {
            let boardBg = isExpressway
                ? UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.97 * fade)
                : UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 0.97 * fade)
            let boardRim = UIColor.white.withAlphaComponent(0.95 * fade)

            if !detectedBoards.isEmpty {
                // Render exact AI-scanned Vietnamese gantry boards mounted across the 3D truss!
                let sorted = detectedBoards.sorted { $0.slot < $1.slot }.prefix(3)
                for board in sorted {
                    let slotXM: CGFloat
                    if board.slot < 0 {
                        slotXM = cam.laneSlotXMeters(0.5)
                    } else if board.slot > 0 {
                        slotXM = cam.laneSlotXMeters(CGFloat(laneCount) - 0.5)
                    } else {
                        slotXM = cam.laneSlotXMeters(CGFloat(laneCount) * 0.5)
                    }
                    let bHalfW: CGFloat = min(cam.laneWidthM * 0.72, 2.35)
                    let pBL = cam.project(xM: slotXM - bHalfW, heightM: lowerChordH - 0.25, zM: gantryZ - 0.05)
                    let pTR = cam.project(xM: slotXM + bHalfW, heightM: upperChordH + 0.35, zM: gantryZ - 0.05)
                    let rect = CGRect(x: pBL.x, y: pTR.y, width: max(26, pTR.x - pBL.x), height: max(14, pBL.y - pTR.y))
                    let bg = board.isExpresswayGreen
                        ? UIColor(red: 4/255, green: 120/255, blue: 87/255, alpha: 0.97 * fade)
                        : boardBg
                    ctx.setFillColor(bg.cgColor)
                    ctx.setStrokeColor(boardRim.cgColor)
                    ctx.setLineWidth(max(1.1, ppm * 0.08))
                    ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: max(2.0, ppm * 0.16)).cgPath)
                    ctx.drawPath(using: .fillStroke)

                    let f = UIFont.systemFont(ofSize: max(7.0, min(11.5, rect.height * 0.38)), weight: .bold)
                    let ps = NSMutableParagraphStyle()
                    ps.alignment = .center
                    ps.lineBreakMode = .byTruncatingTail
                    let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white.withAlphaComponent(fade), .paragraphStyle: ps]
                    let sz = (board.title as NSString).size(withAttributes: attrs)
                    (board.title as NSString).draw(in: CGRect(x: rect.minX + 3, y: rect.midY - sz.height * 0.5 - rect.height * 0.10, width: rect.width - 6, height: sz.height), withAttributes: attrs)

                    let arr = "↓" as NSString
                    let asz = arr.size(withAttributes: attrs)
                    arr.draw(at: CGPoint(x: rect.midX - asz.width * 0.5, y: rect.maxY - asz.height - 1), withAttributes: attrs)
                }
            } else {
                // Render authentic lane-by-lane QCVN 41:2019 panels centered precisely over each forward lane!
                for laneIdx in 0..<laneCount {
                    let laneCenterXM = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                    let panelHalfW: CGFloat = cam.laneWidthM * 0.39
                    let pBL = cam.project(xM: laneCenterXM - panelHalfW, heightM: lowerChordH - 0.18, zM: gantryZ - 0.05)
                    let pTR = cam.project(xM: laneCenterXM + panelHalfW, heightM: upperChordH + 0.28, zM: gantryZ - 0.05)
                    let wPx = pTR.x - pBL.x
                    let hPx = pBL.y - pTR.y
                    guard wPx >= 14.0 && hPx >= 11.0 else { continue }
                    let rect = CGRect(x: pBL.x, y: pTR.y, width: wPx, height: hPx)

                    // Top luminaire hood bar
                    ctx.setFillColor(steelDarkCol.cgColor)
                    ctx.fill(CGRect(x: rect.minX + rect.width * 0.18, y: rect.minY - max(1.5, ppm * 0.10), width: rect.width * 0.64, height: max(1.5, ppm * 0.10)))

                    // Retroreflective panel with crisp QCVN white border
                    let cr = max(2.0, min(5.0, ppm * 0.15))
                    ctx.setFillColor(boardBg.cgColor)
                    ctx.setStrokeColor(boardRim.cgColor)
                    ctx.setLineWidth(max(1.0, min(2.0, ppm * 0.08)))
                    ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: cr).cgPath)
                    ctx.drawPath(using: .fillStroke)

                    let token = turnLanes[min(laneIdx, turnLanes.count - 1)]
                    let arrowGlyph: String
                    if token.contains("left") && !token.contains("through") {
                        arrowGlyph = "↰"
                    } else if token.contains("right") && !token.contains("through") {
                        arrowGlyph = "↱"
                    } else if isExpressway {
                        arrowGlyph = "↓"
                    } else {
                        arrowGlyph = "↑"
                    }

                    // Upper badge: QCVN speed limit roundel per lane (expressway/camera) OR lane code
                    if (isExpressway || hasEnforcementCameras) && hPx >= 16.0 {
                        let laneSpd = (isExpressway && laneIdx == laneCount - 1 && laneCount >= 3) ? max(60, speedLimitKmh - 20) : speedLimitKmh
                        let r = min(wPx * 0.24, hPx * 0.24)
                        let cPt = CGPoint(x: rect.midX, y: rect.minY + hPx * 0.34)
                        let cRect = CGRect(x: cPt.x - r, y: cPt.y - r, width: r * 2, height: r * 2)
                        ctx.setFillColor(UIColor.white.withAlphaComponent(fade).cgColor)
                        ctx.fillEllipse(in: cRect)
                        ctx.setStrokeColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: fade).cgColor)
                        ctx.setLineWidth(max(1.2, r * 0.25))
                        ctx.strokeEllipse(in: cRect.insetBy(dx: r * 0.12, dy: r * 0.12))

                        let sTxt = "\(laneSpd)" as NSString
                        let sf = UIFont.monospacedDigitSystemFont(ofSize: max(5.5, r * 0.86), weight: .black)
                        let sa: [NSAttributedString.Key: Any] = [.font: sf, .foregroundColor: UIColor.black.withAlphaComponent(fade)]
                        let ssz = sTxt.size(withAttributes: sa)
                        sTxt.draw(at: CGPoint(x: cPt.x - ssz.width * 0.5, y: cPt.y - ssz.height * 0.5), withAttributes: sa)

                        let af = UIFont.systemFont(ofSize: max(7.0, hPx * 0.30), weight: .heavy)
                        let aa: [NSAttributedString.Key: Any] = [.font: af, .foregroundColor: UIColor.white.withAlphaComponent(fade)]
                        let asz = (arrowGlyph as NSString).size(withAttributes: aa)
                        (arrowGlyph as NSString).draw(at: CGPoint(x: rect.midX - asz.width * 0.5, y: rect.maxY - asz.height - 1.5), withAttributes: aa)
                    } else {
                        let topLabel = (!roadName.isEmpty && laneIdx == laneCount / 2 && wPx >= 34)
                            ? String(roadName.prefix(10)).uppercased()
                            : (laneIdx == laneCount - 1 && !isExpressway ? "Ô TÔ • XM" : "LÀN \(laneIdx + 1)")
                        let tf = UIFont.systemFont(ofSize: max(5.5, min(9.5, hPx * 0.24)), weight: .bold)
                        let ps = NSMutableParagraphStyle()
                        ps.alignment = .center
                        ps.lineBreakMode = .byTruncatingTail
                        let ta: [NSAttributedString.Key: Any] = [.font: tf, .foregroundColor: UIColor.white.withAlphaComponent(0.95 * fade), .paragraphStyle: ps]
                        let tsz = (topLabel as NSString).size(withAttributes: ta)
                        (topLabel as NSString).draw(in: CGRect(x: rect.minX + 2, y: rect.minY + hPx * 0.14, width: rect.width - 4, height: tsz.height), withAttributes: ta)

                        let af = UIFont.systemFont(ofSize: max(8.0, min(14.0, hPx * 0.38)), weight: .black)
                        let aa: [NSAttributedString.Key: Any] = [.font: af, .foregroundColor: UIColor.white.withAlphaComponent(fade)]
                        let asz = (arrowGlyph as NSString).size(withAttributes: aa)
                        (arrowGlyph as NSString).draw(at: CGPoint(x: rect.midX - asz.width * 0.5, y: rect.maxY - asz.height - 1.5), withAttributes: aa)
                    }
                }
            }
        }

        // 4. 3D Overhead Enforcement Speed / Red-Light Camera Housings & IR Strobe Pods under the Gantry Truss!
        if hasEnforcementCameras && ppm >= 1.4 {
            for laneIdx in 0..<laneCount {
                let lx = cam.laneSlotXMeters(CGFloat(laneIdx) + 0.5)
                let mountPt = cam.project(xM: lx, heightM: lowerChordH, zM: gantryZ)
                let camPt = cam.project(xM: lx, heightM: lowerChordH - 0.34, zM: gantryZ)
                let cw = max(4.5, min(13.0, ppm * 0.34))
                let ch = max(3.2, min(9.0, ppm * 0.22))

                // Drop bracket arm
                ctx.setStrokeColor(steelDarkCol.cgColor)
                ctx.setLineWidth(max(1.1, ppm * 0.08))
                ctx.move(to: mountPt); ctx.addLine(to: camPt); ctx.strokePath()

                // White weatherproof camera housing + dark lens barrel
                let box = CGRect(x: camPt.x - cw * 0.5, y: camPt.y - ch * 0.5, width: cw, height: ch)
                ctx.setFillColor(UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 0.98 * fade).cgColor)
                ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 1.8).cgPath)
                ctx.fillPath()

                let lensR = max(1.1, ch * 0.28)
                ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: fade).cgColor)
                ctx.fillEllipse(in: CGRect(x: camPt.x - lensR, y: camPt.y - lensR * 0.7, width: lensR * 2, height: lensR * 2))

                // Subtle red/amber status LED on enforcement camera
                let ledCol = isRedLightCam
                    ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: fade)
                    : UIColor(red: 56/255, green: 189/255, blue: 248/255, alpha: fade)
                ctx.setFillColor(ledCol.cgColor)
                ctx.fillEllipse(in: CGRect(x: box.maxX - 2.4, y: box.minY + 1.0, width: 1.6, height: 1.6))
            }
        }

        ctx.restoreGState()
    }

    // MARK: - True 3D Roadside Architecture (Bridge Parapets, Curbs, Guardrails, Corner Signals, 3D Buildings & Trees)
    private func draw3DRoadsideArchitecture(
        ctx: CGContext,
        cam: Adas3DCamera,
        roadLeftXM: CGFloat,
        roadRightXM: CGFloat,
        branches: [AdasSideBranch],
        tunnelPortalZ: CGFloat?,
        isBridgeDeck: Bool,
        isDark: Bool,
        isNightGlow: Bool,
        isExpressway: Bool,
        avoidSide: Int?
    ) {
        let maxArchZ = tunnelPortalZ.map { max(cam.nearZ + 1.0, $0) } ?? 125.0

        func inBranchGap(zM: CGFloat, side: Int) -> Bool {
            branches.contains {
                ($0.side == 0 || $0.side == side) && abs(zM - $0.distM) < ($0.widthM * 0.65 + 1.6)
            }
        }

        ctx.saveGState()

        // A. Elevated Bridge Viaduct Mode (`osmCtx.isBridge`): Continuous 3D Concrete Bridge Parapets + Twin Steel Handrails!
        if isBridgeDeck {
            let parapetH: CGFloat = 0.90
            let railH: CGFloat = 1.18
            let innerWallCol = isDark
                ? UIColor(red: 56/255, green: 70/255, blue: 92/255, alpha: 0.96)
                : UIColor(red: 176/255, green: 188/255, blue: 204/255, alpha: 0.98)
            let topCapCol = isDark
                ? UIColor(red: 88/255, green: 106/255, blue: 132/255, alpha: 0.96)
                : UIColor(red: 232/255, green: 238/255, blue: 246/255, alpha: 0.98)
            let steelRailCol = isDark
                ? UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.90)
                : UIColor(red: 112/255, green: 128/255, blue: 148/255, alpha: 0.92)

            let steps = 26
            for side in [-1, 1] {
                let edgeX = (side < 0) ? roadLeftXM : roadRightXM
                let outerX = (side < 0) ? (roadLeftXM - 0.38) : (roadRightXM + 0.38)

                // Concrete parapet inner vertical face
                let facePath = UIBezierPath()
                for s in 0...steps {
                    let z = cam.nearZ + (maxArchZ - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                    let pt = cam.project(xM: edgeX, heightM: 0, zM: z)
                    if s == 0 { facePath.move(to: pt) } else { facePath.addLine(to: pt) }
                }
                for s in stride(from: steps, through: 0, by: -1) {
                    let z = cam.nearZ + (maxArchZ - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                    facePath.addLine(to: cam.project(xM: edgeX, heightM: parapetH, zM: z))
                }
                facePath.close()
                ctx.setFillColor(innerWallCol.cgColor)
                ctx.addPath(facePath.cgPath)
                ctx.fillPath()

                // Concrete parapet top coping
                let capPath = build3DRibbonPath(cam: cam, leftXM: min(edgeX, outerX), rightXM: max(edgeX, outerX), zStart: cam.nearZ, zEnd: maxArchZ, heightM: parapetH, steps: steps)
                ctx.setFillColor(topCapCol.cgColor)
                ctx.addPath(capPath.cgPath)
                ctx.fillPath()

                // Top galvanized steel handrail tube + stanchion posts every 6m
                let midRailX = (edgeX + outerX) * 0.5
                ctx.setStrokeColor(steelRailCol.cgColor)
                ctx.setLineWidth(1.5)
                ctx.beginPath()
                for s in 0...steps {
                    let z = cam.nearZ + (maxArchZ - cam.nearZ) * pow(CGFloat(s) / CGFloat(steps), 2)
                    let pt = cam.project(xM: midRailX, heightM: railH, zM: z)
                    if s == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                }
                ctx.strokePath()

                let postPeriod: CGFloat = 6.0
                let pOff = worldScrollMeters.truncatingRemainder(dividingBy: postPeriod)
                var pz = postPeriod - pOff
                while pz < min(95.0, maxArchZ) {
                    if pz >= cam.nearZ {
                        let pb = cam.project(xM: midRailX, heightM: parapetH, zM: pz)
                        let pt = cam.project(xM: midRailX, heightM: railH, zM: pz)
                        ctx.setLineWidth(max(1.0, cam.pxPerMeter(atZ: pz) * 0.08))
                        ctx.move(to: pb); ctx.addLine(to: pt); ctx.strokePath()
                    }
                    pz += postPeriod
                }
            }
            ctx.restoreGState()
            return
        }

        // B. Ground-Level Raised 3D Concrete Sidewalk Curbs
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
                let z0 = cam.nearZ + (maxArchZ - cam.nearZ) * (u0 * u0)
                let z1 = cam.nearZ + (maxArchZ - cam.nearZ) * (u1 * u1)
                let zMid = (z0 + z1) * 0.5
                if inBranchGap(zM: zMid, side: side) { continue }
                let fade = cam.distanceFade(atZ: zMid, fadeStartZ: 74.0)
                guard fade > 0.05 else { continue }

                let b0 = cam.project(xM: edgeXM, heightM: 0, zM: z0)
                let b1 = cam.project(xM: edgeXM, heightM: 0, zM: z1)
                let t1 = cam.project(xM: edgeXM, heightM: curbHeightM, zM: z1)
                let t0 = cam.project(xM: edgeXM, heightM: curbHeightM, zM: z0)
                ctx.setFillColor(curbFaceCol.withAlphaComponent(fade).cgColor)
                ctx.beginPath()
                ctx.move(to: b0); ctx.addLine(to: b1); ctx.addLine(to: t1); ctx.addLine(to: t0); ctx.closePath()
                ctx.fillPath()

                ctx.setFillColor(curbTopCol.withAlphaComponent(fade).cgColor)
                drawGroundQuad(ctx: ctx, cam: cam, x0Near: min(edgeXM, outerXM), x1Near: max(edgeXM, outerXM), zNear: z0, x0Far: min(edgeXM, outerXM), x1Far: max(edgeXM, outerXM), zFar: z1, heightM: curbHeightM)
            }
        }

        // (3D Standing Cantilever Traffic Light Masts are rendered in full 3D detail via `draw3DStandingTrafficLightPoles`)

        // D. 3D Highway W-Beam Galvanized Guardrail OR Minimalist 3D Urban Buildings & Trees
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
                let postPeriod: CGFloat = 8.0
                let pOff = worldScrollMeters.truncatingRemainder(dividingBy: postPeriod)
                var pz = postPeriod - pOff
                while pz < min(95.0, maxArchZ) {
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
                let rSteps = 22
                for i in stride(from: rSteps - 1, through: 0, by: -1) {
                    let u0 = CGFloat(i) / CGFloat(rSteps)
                    let u1 = CGFloat(i + 1) / CGFloat(rSteps)
                    let z0 = cam.nearZ + (min(110.0, maxArchZ) - cam.nearZ) * (u0 * u0)
                    let z1 = cam.nearZ + (min(110.0, maxArchZ) - cam.nearZ) * (u1 * u1)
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
            let blockPeriod: CGFloat = 24.0
            let bOff = worldScrollMeters.truncatingRemainder(dividingBy: blockPeriod)
            let baseIndex = Int(floor(worldScrollMeters / blockPeriod))

            for slot in stride(from: 5, through: 0, by: -1) {
                let zNear = CGFloat(slot) * blockPeriod + (blockPeriod - bOff) - 6.0
                let zFar = zNear + 12.5
                guard zNear >= cam.nearZ + 2.0 && zFar <= maxArchZ else { continue }
                let fade = cam.distanceFade(atZ: zNear, fadeStartZ: 64.0)
                guard fade > 0.06 else { continue }

                for side in [-1, 1] {
                    let midZ = (zNear + zFar) * 0.5
                    if inBranchGap(zM: midZ, side: side) || inBranchGap(zM: zNear, side: side) || inBranchGap(zM: zFar, side: side) {
                        continue
                    }
                    let worldId = baseIndex + slot + (side < 0 ? 17 : 53)
                    let hHash = abs((worldId * 37 + 13) % 100)
                    let heightM: CGFloat = 4.6 + CGFloat(hHash % 10) * 1.15
                    let setbackM: CGFloat = 5.6 + CGFloat((hHash / 10) % 3) * 0.9
                    let depthXM: CGFloat = 7.5 + CGFloat(hHash % 4) * 1.6

                    let innerX = (side < 0) ? (roadLeftXM - setbackM) : (roadRightXM + setbackM)
                    let outerX = (side < 0) ? (innerX - depthXM) : (innerX + depthXM)

                    let testPt = cam.project(xM: innerX, heightM: 0, zM: zNear)
                    if (side < 0 && testPt.x < -40) || (side > 0 && testPt.x > cam.width + 40) { continue }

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

                    ctx.setFillColor(sideFaceCol.cgColor)
                    ctx.beginPath()
                    ctx.move(to: pInB0); ctx.addLine(to: pInB1); ctx.addLine(to: pInT1); ctx.addLine(to: pInT0); ctx.closePath()
                    ctx.fillPath()

                    ctx.setFillColor(frontFaceCol.cgColor)
                    ctx.beginPath()
                    ctx.move(to: pOutB0); ctx.addLine(to: pInB0); ctx.addLine(to: pInT0); ctx.addLine(to: pOutT0); ctx.closePath()
                    ctx.fillPath()

                    if pInT0.y > cam.horizonY - 2 {
                        ctx.setFillColor(roofFaceCol.cgColor)
                        ctx.beginPath()
                        ctx.move(to: pOutT0); ctx.addLine(to: pInT0); ctx.addLine(to: pInT1); ctx.addLine(to: pOutT1); ctx.closePath()
                        ctx.fillPath()
                    }

                    ctx.setStrokeColor(edgeStroke.cgColor)
                    ctx.setLineWidth(0.75)
                    ctx.beginPath()
                    ctx.move(to: pInB0); ctx.addLine(to: pInT0); ctx.addLine(to: pInT1)
                    ctx.move(to: pInT0); ctx.addLine(to: pOutT0)
                    ctx.strokePath()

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

                    let treeZ = zNear - 4.2
                    if treeZ >= cam.nearZ + 2.5 && !inBranchGap(zM: treeZ, side: side) {
                        let skipForRoadName = (avoidSide == side && treeZ >= 9.0 && treeZ <= 42.0)
                        if !skipForRoadName {
                            let treeX = (side < 0) ? (roadLeftXM - 3.2) : (roadRightXM + 3.2)
                            let tBase = cam.project(xM: treeX, heightM: 0, zM: treeZ)
                            let tTop = cam.project(xM: treeX, heightM: 2.8, zM: treeZ)
                            let tPpm = cam.pxPerMeter(atZ: treeZ)
                            if tBase.x > -20 && tBase.x < cam.width + 20 && tPpm > 1.8 {
                                let tFade = cam.distanceFade(atZ: treeZ, fadeStartZ: 56.0)
                                ctx.setFillColor(UIColor.black.withAlphaComponent((isDark ? 0.26 : 0.14) * tFade).cgColor)
                                ctx.fillEllipse(in: CGRect(x: tBase.x - tPpm * 0.9, y: tBase.y - tPpm * 0.22, width: tPpm * 1.8, height: tPpm * 0.44))
                                ctx.setStrokeColor((isDark ? UIColor(red: 71/255, green: 62/255, blue: 56/255, alpha: 0.85 * tFade) : UIColor(red: 120/255, green: 102/255, blue: 88/255, alpha: 0.85 * tFade)).cgColor)
                                ctx.setLineWidth(max(1.2, tPpm * 0.16))
                                ctx.move(to: tBase); ctx.addLine(to: tTop); ctx.strokePath()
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

    // MARK: - v4.2.0 Smart Overlays (Motorbike Cut-In Edge Flash, 3D Junction/ETC Guide & Driver Fatigue Pill)
    private func drawV42SmartOverlays(ctx: CGContext, width w: CGFloat, height h: CGFloat, topInset: CGFloat, snap: TelemetrySnapshot) {
        // 1. Directional Red-Amber Edge Flash on Motorbike Cut-In
        if cutInSide != 0 && cutInFlashAlpha > 0.04 {
            ctx.saveGState()
            let edgeW = min(92.0, w * 0.22)
            let isRight = (cutInSide > 0)
            let startPt = CGPoint(x: isRight ? w : 0, y: h * 0.5)
            let endPt = CGPoint(x: isRight ? (w - edgeW) : edgeW, y: h * 0.5)
            let cols: [CGColor] = [
                UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.72 * cutInFlashAlpha).cgColor,
                UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 0.0).cgColor
            ]
            if let grad = CGGradient(colorsSpace: rgbColorSpace, colors: cols as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: startPt, end: endPt, options: [])
            }
            let warnText = isRight ? "⚠️ XE MÁY TẠT PHẢI!" : "⚠️ XE MÁY TẠT TRÁI!"
            let f = UIFont.systemFont(ofSize: 13.0, weight: .black)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white]
            let sz = (warnText as NSString).size(withAttributes: attrs)
            let pillW = sz.width + 26.0
            let pillRect = CGRect(x: (w - pillW) * 0.5, y: topInset + 44.0, width: pillW, height: 30.0)
            ctx.setFillColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 0.94 * cutInFlashAlpha).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: 15.0).cgPath)
            ctx.fillPath()
            (warnText as NSString).draw(at: CGPoint(x: pillRect.midX - sz.width * 0.5, y: pillRect.midY - sz.height * 0.5), withAttributes: attrs)
            ctx.restoreGState()
        }

        // 2. 3D Junction View & ETC Non-Stop Toll Lane Banner (< 300m to complex turn or toll gantry)
        let hasEtcBoard = snap.detectedGantryBoards.contains {
            let t = $0.title.uppercased()
            return t.contains("ETC") || t.contains("THU PHÍ") || t.contains("TRẠM")
        }
        let showJunction = (snap.navTurnDirection != 0 && (snap.navTurnDistanceMeters ?? 999) <= 300) || hasEtcBoard
        if showJunction && cutInFlashAlpha <= 0.1 {
            ctx.saveGState()
            let jText: String
            if hasEtcBoard {
                jText = "🛣️ LÀN ETC KHÔNG DỪNG • Giữ làn trái/giữa"
            } else {
                let d = snap.navTurnDistanceMeters ?? 0
                jText = snap.navTurnDirection < 0 ? "↖️ Nút giao \(d)m • Vào làn rẽ trái" : "↗️ Nút giao \(d)m • Vào làn rẽ phải"
            }
            let f = UIFont.systemFont(ofSize: 11.5, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor.white]
            let sz = (jText as NSString).size(withAttributes: attrs)
            let pillW = min(w - 28.0, sz.width + 24.0)
            let pillRect = CGRect(x: (w - pillW) * 0.5, y: topInset + 42.0, width: pillW, height: 26.0)
            let bgCol = hasEtcBoard
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 0.92).cgColor
                : UIColor(red: 109/255, green: 40/255, blue: 217/255, alpha: 0.92).cgColor
            ctx.setFillColor(bgCol)
            ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: 13.0).cgPath)
            ctx.fillPath()
            (jText as NSString).draw(at: CGPoint(x: pillRect.midX - sz.width * 0.5, y: pillRect.midY - sz.height * 0.5), withAttributes: attrs)
            ctx.restoreGState()
        }

        // 3. Driver Fatigue Alert Pill (Continuous >= 120 min or repeated weaving)
        if let fText = snap.fatigueWarningText ?? (snap.continuousDriveMinutes >= 120 ? "☕ Đã lái \(snap.continuousDriveMinutes) phút — Nên nghỉ ngơi!" : nil) {
            ctx.saveGState()
            let f = UIFont.systemFont(ofSize: 11.5, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1)]
            let sz = (fText as NSString).size(withAttributes: attrs)
            let pillW = min(w - 32.0, sz.width + 24.0)
            let pillRect = CGRect(x: (w - pillW) * 0.5, y: topInset + (showJunction ? 74.0 : 42.0), width: pillW, height: 26.0)
            ctx.setFillColor(UIColor(red: 251/255, green: 191/255, blue: 36/255, alpha: 0.96).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: pillRect, cornerRadius: 13.0).cgPath)
            ctx.fillPath()
            (fText as NSString).draw(at: CGPoint(x: pillRect.midX - sz.width * 0.5, y: pillRect.midY - sz.height * 0.5), withAttributes: attrs)
            ctx.restoreGState()
        }
    }

}
