import UIKit
import MapKit
import RealityKit
import CoreLocation
import QuartzCore
import simd

// MARK: - Transparent 60/120Hz RealityKit 3D Overlay Synced 1:1 to MKMapView

/// Manages a transparent non-AR `ARView` layered directly above `MKMapView` with zero touch interception.
/// Synchronizes a `PerspectiveCamera` to `MKMapView.camera` via `CADisplayLink` so 3D emerald-green
/// lane-hugging guidance ribbons, right-side QCVN 41 signs, overpasses, and buildings stay rock-solid.
final class LaneView3DOverlayController: NSObject {

    let arView: ARView
    private weak var mapView: MKMapView?
    private let rootAnchor = AnchorEntity(world: .zero)
    private let cameraEntity = PerspectiveCamera()
    private let sunLight = DirectionalLight()
    private let fillLight = DirectionalLight()

    private let dynamicGuidanceRoot = Entity()
    private let dynamicSignsRoot = Entity()
    private let urbanStructuresRoot = Entity()
    private let egoChevronEntity: Entity
    private var guidanceRibbonEntity: ModelEntity?

    private var projection: LV3DENUProjection
    private var displayLink: CADisplayLink?
    private var isDarkTheme: Bool = false
    private var chevronScrollPhase: Float = 0.0
    private var lastFrameTimestamp: CFTimeInterval = 0.0
    private var lastChevronMatUpdate: CFTimeInterval = 0.0

    // Diffing signatures to avoid rebuilding 3D meshes unnecessarily
    private var lastStructureSignature: Int = 0
    private var lastSignSignature: String = ""
    private var lastGuidanceRebuildTime: CFTimeInterval = 0.0
    private var latestEgoLocalPos: SIMD3<Float> = .zero

    /// Overlay only renders when camera is zoomed in enough for 3D LaneView (< 650m distance).
    private let maxVisibleCameraDistanceM: CLLocationDistance = 650.0

    init(mapView: MKMapView, initialOrigin: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)) {
        self.mapView = mapView
        self.projection = LV3DENUProjection(origin: initialOrigin)
        self.arView = ARView(frame: mapView.bounds, cameraMode: .nonAR, automaticallyConfigureSession: false)
        self.egoChevronEntity = LV3DAssetFactory.makeVehicleChevronEntity()
        super.init()

        configureARView()
        configureSceneHierarchy()
    }

    deinit {
        stopSync()
    }

    // MARK: - Setup

    private func configureARView() {
        arView.translatesAutoresizingMaskIntoConstraints = false
        arView.environment.background = .color(.clear)
        arView.backgroundColor = .clear
        arView.isOpaque = false
        arView.isUserInteractionEnabled = false
        arView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain]
    }

    private func configureSceneHierarchy() {
        // Perspective camera matching Apple Maps 3D projection
        cameraEntity.camera.fieldOfViewInDegrees = 30.0
        cameraEntity.camera.near = 1.0
        cameraEntity.camera.far = 1800.0
        rootAnchor.addChild(cameraEntity)

        // Primary sun + soft opposite fill light (Day / Night PBR)
        sunLight.light.intensity = 1800
        sunLight.light.color = UIColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1.0)
        sunLight.look(at: .zero, from: SIMD3<Float>(45, 85, 50), relativeTo: nil)
        rootAnchor.addChild(sunLight)

        fillLight.light.intensity = 700
        fillLight.light.color = UIColor(red: 219/255, green: 234/255, blue: 254/255, alpha: 1.0)
        fillLight.look(at: .zero, from: SIMD3<Float>(-45, 50, -40), relativeTo: nil)
        rootAnchor.addChild(fillLight)

        rootAnchor.addChild(urbanStructuresRoot)
        rootAnchor.addChild(dynamicGuidanceRoot)
        rootAnchor.addChild(dynamicSignsRoot)

        egoChevronEntity.isEnabled = false
        rootAnchor.addChild(egoChevronEntity)

        arView.scene.addAnchor(rootAnchor)
    }

    /// Attaches transparent `arView` directly above `mapView` inside `containerView` with full-bleed constraints.
    func attach(to containerView: UIView, above targetMapView: MKMapView) {
        self.mapView = targetMapView
        if arView.superview == nil {
            containerView.insertSubview(arView, aboveSubview: targetMapView)
            NSLayoutConstraint.activate([
                arView.topAnchor.constraint(equalTo: targetMapView.topAnchor),
                arView.leadingAnchor.constraint(equalTo: targetMapView.leadingAnchor),
                arView.trailingAnchor.constraint(equalTo: targetMapView.trailingAnchor),
                arView.bottomAnchor.constraint(equalTo: targetMapView.bottomAnchor)
            ])
        }
        startSync()
    }

    func startSync() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopSync() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func setVisible(_ visible: Bool) {
        arView.isHidden = !visible
        if visible {
            startSync()
        } else {
            stopSync()
        }
    }

    func applyTheme(isDark: Bool) {
        isDarkTheme = isDark
        sunLight.light.intensity = isDark ? 950 : 1850
        sunLight.light.color = isDark
            ? UIColor(red: 186/255, green: 230/255, blue: 253/255, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1.0)
        fillLight.light.intensity = isDark ? 480 : 750
        fillLight.light.color = isDark
            ? UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0)
            : UIColor(red: 219/255, green: 234/255, blue: 254/255, alpha: 1.0)
        lastStructureSignature = 0
        lastGuidanceRebuildTime = 0
    }

    // MARK: - Telemetry & Route Ingestion

    func update(
        snapshot: TelemetrySnapshot,
        routePolyline: MKPolyline?,
        isNavigating: Bool
    ) {
        guard !arView.isHidden else { return }

        let egoCoord = snapshot.snappedCoordinate ?? snapshot.currentLocation?.coordinate
        if let ego = egoCoord {
            if projection.reanchorIfNeeded(to: ego) {
                lastStructureSignature = 0
                lastSignSignature = ""
                lastGuidanceRebuildTime = 0
            }
            let localEgo = projection.project(ego, altitude: 0.0)
            latestEgoLocalPos = localEgo
            egoChevronEntity.isEnabled = isNavigating
            if isNavigating {
                egoChevronEntity.position = localEgo
                // courseDeg: 0 = North (-Z), 90 = East (+X) -> RealityKit yaw is -courseRad around +Y
                let yawRad = -Float(snapshot.courseDeg * .pi / 180.0)
                egoChevronEntity.orientation = simd_quatf(angle: yawRad, axis: SIMD3<Float>(0, 1, 0))
            }
        } else {
            egoChevronEntity.isEnabled = false
        }

        // 1. Update rich emerald-green lane-hugging guidance ribbon
        let now = CACurrentMediaTime()
        if isNavigating, let poly = routePolyline, let ego = egoCoord {
            if now - lastGuidanceRebuildTime >= 0.35 {
                lastGuidanceRebuildTime = now
                rebuildGuidanceRibbon(polyline: poly, egoCoord: ego, snapshot: snapshot)
            }
        } else if let ribbon = guidanceRibbonEntity {
            ribbon.removeFromParent()
            guidanceRibbonEntity = nil
        }

        // 2. Update right-side QCVN 41 roadside signs & gantries facing driver
        if let ego = egoCoord {
            rebuildRoadsideSignsIfNeeded(snapshot: snapshot, egoCoord: ego)
        }

        // 3. Update 3D overpasses & urban buildings from live OSM geometries
        rebuildUrbanStructuresIfNeeded(snapshot: snapshot, egoCoord: egoCoord)
    }

    private func rebuildGuidanceRibbon(
        polyline: MKPolyline,
        egoCoord: CLLocationCoordinate2D,
        snapshot: TelemetrySnapshot
    ) {
        let maneuver: LV3DManeuverDirection
        if snapshot.navTurnDirection < 0 {
            maneuver = .left
        } else if snapshot.navTurnDirection > 0 {
            maneuver = .right
        } else {
            maneuver = .straight
        }

        let lanes = snapshot.visualLaneCount ?? snapshot.autoLaneCount
        let distToTurn: Double? = snapshot.navTurnDistanceMeters.map { Double($0) }
        let points = LV3DLaneRibbonSolver.buildLaneHuggingPoints(
            polyline: polyline,
            egoCoord: egoCoord,
            projection: projection,
            laneCount: lanes,
            isOneWay: false,
            maneuver: maneuver,
            distanceToManeuverM: distToTurn,
            maxAheadM: 145.0
        )

        guidanceRibbonEntity?.removeFromParent()
        if let entity = LV3DAssetFactory.makeGuidanceRibbonEntity(points: points, width: 1.65, isDark: isDarkTheme) {
            dynamicGuidanceRoot.addChild(entity)
            guidanceRibbonEntity = entity
        } else {
            guidanceRibbonEntity = nil
        }
    }

    private func rebuildRoadsideSignsIfNeeded(snapshot: TelemetrySnapshot, egoCoord: CLLocationCoordinate2D) {
        let speedLimit = snapshot.speedLimitKmh
        let hasGantry = !snapshot.detectedGantryBoards.isEmpty
        let headingBucket = Int((snapshot.courseDeg / 15.0).rounded())
        let sig = "\(speedLimit)_\(hasGantry)_\(snapshot.autoLaneCount)_\(headingBucket)"
        guard sig != lastSignSignature else { return }
        lastSignSignature = sig

        dynamicSignsRoot.children.removeAll()

        let egoLocal = projection.project(egoCoord, altitude: 0.0)
        let headingRad = Float(snapshot.courseDeg * .pi / 180.0)
        let fx = sin(headingRad)
        let fz = -cos(headingRad)
        let rx = cos(headingRad)
        let rz = sin(headingRad)

        let halfRoadW = max(5.2, Float(max(2, snapshot.autoLaneCount)) * 1.75 + 1.4)

        // Right-side P.127 speed limit sign 38m ahead on right sidewalk facing driver
        let speedSignPos = SIMD3<Float>(
            egoLocal.x + fx * 38.0 + rx * halfRoadW,
            0.0,
            egoLocal.z + fz * 38.0 + rz * halfRoadW
        )
        let speedPlacement = LV3DRoadSideSignPlacement(
            id: "speed_p127",
            kind: .speedLimit(speedLimit),
            position: speedSignPos,
            trafficHeadingRad: headingRad
        )
        dynamicSignsRoot.addChild(LV3DAssetFactory.makeRoadsideSignEntity(placement: speedPlacement))

        // Right-side R.412 lane allocation sign 68m ahead on right sidewalk facing driver
        let laneSignPos = SIMD3<Float>(
            egoLocal.x + fx * 68.0 + rx * halfRoadW,
            0.0,
            egoLocal.z + fz * 68.0 + rz * halfRoadW
        )
        let lanePlacement = LV3DRoadSideSignPlacement(
            id: "lane_r412",
            kind: .laneAllocation("LÀN Ô TÔ\nXE MÁY"),
            position: laneSignPos,
            trafficHeadingRad: headingRad
        )
        dynamicSignsRoot.addChild(LV3DAssetFactory.makeRoadsideSignEntity(placement: lanePlacement))

        // Optional overhead gantry if AI Vision detected a gantry board
        if let gantry = snapshot.detectedGantryBoards.first {
            let gantryEntity = LV3DAssetFactory.makeOverheadGantryEntity(
                spanMeters: halfRoadW * 2.0,
                title: gantry.title,
                isExpressway: false
            )
            gantryEntity.position = SIMD3<Float>(egoLocal.x + fx * 85.0, 0.0, egoLocal.z + fz * 85.0)
            gantryEntity.orientation = simd_quatf(angle: -headingRad, axis: SIMD3<Float>(0, 1, 0))
            dynamicSignsRoot.addChild(gantryEntity)
        }
    }

    private func rebuildUrbanStructuresIfNeeded(snapshot: TelemetrySnapshot, egoCoord: CLLocationCoordinate2D?) {
        let sig = snapshot.osmRoadGeometries.count ^ (snapshot.osmAreaPolygons.count << 8) ^ (isDarkTheme ? 1 : 0)
        guard sig != lastStructureSignature else { return }
        lastStructureSignature = sig

        urbanStructuresRoot.children.removeAll()
        guard let ego = egoCoord else { return }
        let egoLocal = projection.project(ego, altitude: 0.0)

        // 1. Extrude nearby 3D overpasses (bridges) within 260m
        var bridgeCount = 0
        for road in snapshot.osmRoadGeometries where road.isBridge && road.coordinates.count >= 2 {
            let roadW = max(7.0, Float(max(2, road.lanes)) * 3.3)
            for i in 0..<(road.coordinates.count - 1) {
                if bridgeCount >= 24 { break }
                let a = projection.project(road.coordinates[i], altitude: 0.0)
                let b = projection.project(road.coordinates[i + 1], altitude: 0.0)
                let midDist = hypot((a.x + b.x) * 0.5 - egoLocal.x, (a.z + b.z) * 0.5 - egoLocal.z)
                guard midDist <= 260.0 else { continue }
                if let seg = LV3DAssetFactory.makeOverpassSegmentEntity(from: a, to: b, width: roadW, isDark: isDarkTheme) {
                    urbanStructuresRoot.addChild(seg)
                    bridgeCount += 1
                }
            }
        }

        // 2. Extrude nearby 3D buildings within 220m (capped at 28 for smooth 60/120Hz)
        var bldgCount = 0
        for area in snapshot.osmAreaPolygons where area.kind == .building && area.coordinates.count >= 3 {
            if bldgCount >= 28 { break }
            let first = projection.project(area.coordinates[0], altitude: 0.0)
            let dist = hypot(first.x - egoLocal.x, first.z - egoLocal.z)
            guard dist <= 220.0 else { continue }
            let verts = area.coordinates.map { projection.project($0, altitude: 0.0) }
            if let bEntity = LV3DAssetFactory.makeExtrudedBuildingEntity(
                vertices: verts,
                heightMeters: Float(area.heightMeters),
                isDark: isDarkTheme
            ) {
                urbanStructuresRoot.addChild(bEntity)
                bldgCount += 1
            }
        }
    }

    // MARK: - 60/120Hz MKMapCamera Sync + X-Ray Fade (< 30m) + Chevron Scroll

    @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard let map = mapView, !arView.isHidden else { return }
        let cam = map.camera

        // Smooth continuous distance fade (520m -> 780m) so 3D overlay NEVER pops abruptly on zoom!
        let camDist = cam.centerCoordinateDistance
        let fadeStartM: CLLocationDistance = 520.0
        let fadeEndM: CLLocationDistance = 780.0
        let targetAlpha: CGFloat
        if camDist <= 1.0 || camDist >= fadeEndM {
            targetAlpha = 0.0
        } else if camDist <= fadeStartM {
            targetAlpha = 1.0
        } else {
            targetAlpha = CGFloat((fadeEndM - camDist) / (fadeEndM - fadeStartM))
        }
        if arView.alpha < 0.01 && targetAlpha < 0.01 { return }
        if abs(arView.alpha - targetAlpha) > 0.005 {
            arView.alpha = targetAlpha
        }
        guard targetAlpha >= 0.01 else { return }

        // Synchronize RealityKit PerspectiveCamera 1:1 with MKMapView.camera (zero Gimbal Lock at pitch = 0!)
        let centerLocal = projection.project(cam.centerCoordinate, altitude: 0.0)
        let pitchRad = Float(cam.pitch * .pi / 180.0)
        let headingRad = Float(cam.heading * .pi / 180.0)
        let dist = Float(camDist)

        let sinP = sin(pitchRad)
        let cosP = cos(pitchRad)
        let sinH = sin(headingRad)
        let cosH = cos(headingRad)

        let horiz = dist * sinP
        let camY = max(2.0, dist * cosP)
        let camX = centerLocal.x - horiz * sinH
        let camZ = centerLocal.z + horiz * cosH
        // Exact analytical camera-up vector orthogonal to view ray across ALL pitches (0..90 deg)
        let camUp = SIMD3<Float>(cosP * sinH, sinP, -cosP * cosH)

        cameraEntity.look(
            at: centerLocal,
            from: SIMD3<Float>(camX, camY, camZ),
            upVector: camUp,
            relativeTo: nil
        )

        // Show 3D emerald guidance ribbon only when zoomed close enough (avoids double-ribbon clutter at overview zoom)
        dynamicGuidanceRoot.isEnabled = (camDist <= fadeStartM)

        // Throttled 20Hz chevron scroll update (cuts RealityKit material allocations by ~83% at 120Hz!)
        let dt = lastFrameTimestamp > 0 ? min(0.05, link.timestamp - lastFrameTimestamp) : (1.0 / 60.0)
        lastFrameTimestamp = link.timestamp
        if dynamicGuidanceRoot.isEnabled,
           (link.timestamp - lastChevronMatUpdate) >= 0.05,
           let ribbon = guidanceRibbonEntity,
           var unlit = ribbon.model?.materials.first as? UnlitMaterial {
            let scrollDt = lastChevronMatUpdate > 0 ? min(0.12, link.timestamp - lastChevronMatUpdate) : dt
            lastChevronMatUpdate = link.timestamp
            chevronScrollPhase = (chevronScrollPhase - Float(scrollDt) * 1.45).truncatingRemainder(dividingBy: 1.0)
            unlit.textureCoordinateTransform = .init(offset: SIMD2<Float>(0, chevronScrollPhase), scale: SIMD2<Float>(1, 1))
            ribbon.model?.materials = [unlit]
        }

        // Diff-checked iOS 18+ OpacityComponent X-Ray translucency (< 30m) — zero redundant ECS writes!
        for child in urbanStructuresRoot.children where child.name.hasPrefix("LV3D_Overhead_") {
            let d = hypot(child.position.x - latestEgoLocalPos.x, child.position.z - latestEgoLocalPos.z)
            let want: Float = (d < 30.0) ? 0.28 : 1.0
            let cur = child.components[OpacityComponent.self]?.opacity ?? 1.0
            if abs(cur - want) > 0.01 {
                child.components.set(OpacityComponent(opacity: want))
            }
        }
        for child in dynamicSignsRoot.children where child.name.hasPrefix("LV3D_Overhead_") {
            let d = hypot(child.position.x - latestEgoLocalPos.x, child.position.z - latestEgoLocalPos.z)
            let want: Float = (d < 30.0) ? 0.30 : 1.0
            let cur = child.components[OpacityComponent.self]?.opacity ?? 1.0
            if abs(cur - want) > 0.01 {
                child.components.set(OpacityComponent(opacity: want))
            }
        }
    }
}
