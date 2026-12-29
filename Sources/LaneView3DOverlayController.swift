import UIKit
import MapKit
import SceneKit
import CoreLocation
import QuartzCore

// MARK: - Transparent 60/120Hz SceneKit 3D Overlay Synced 1:1 to MKMapView

/// Manages a transparent `SCNView` layered directly above `MKMapView` with zero touch interception.
/// Synchronizes the SceneKit camera to `MKMapView.camera` via `CADisplayLink` so 3D guidance ribbons,
/// right-side QCVN 41 signs, overpasses, and buildings stay rock-solid without reloading map tiles.
final class LaneView3DOverlayController: NSObject {

    let sceneView: SCNView
    private weak var mapView: MKMapView?
    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let ambientLightNode = SCNNode()
    private let sunLightNode = SCNNode()

    private let dynamicGuidanceRoot = SCNNode()
    private let dynamicSignsRoot = SCNNode()
    private let urbanStructuresRoot = SCNNode()
    private var egoChevronNode: SCNNode
    private var guidanceRibbonNode: SCNNode?

    private var projection: LV3DENUProjection
    private var displayLink: CADisplayLink?
    private var isDarkTheme: Bool = false
    private var chevronScrollPhase: Float = 0.0
    private var lastFrameTimestamp: CFTimeInterval = 0.0

    // Diffing signatures to avoid rebuilding 3D meshes unnecessarily
    private var lastStructureSignature: Int = 0
    private var lastSignSignature: String = ""
    private var lastGuidanceRebuildTime: CFTimeInterval = 0.0
    private var latestEgoLocalPos: SCNVector3 = SCNVector3Zero

    /// Overlay only renders when camera is zoomed in enough for 3D LaneView (< 650m distance).
    private let maxVisibleCameraDistanceM: CLLocationDistance = 650.0

    init(mapView: MKMapView, initialOrigin: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)) {
        self.mapView = mapView
        self.projection = LV3DENUProjection(origin: initialOrigin)
        self.sceneView = SCNView(frame: mapView.bounds)
        self.egoChevronNode = LV3DAssetFactory.makeVehicleChevronNode()
        super.init()

        configureSceneView()
        configureSceneHierarchy()
    }

    deinit {
        stopSync()
    }

    // MARK: - Setup

    private func configureSceneView() {
        sceneView.translatesAutoresizingMaskIntoConstraints = false
        sceneView.scene = scene
        sceneView.backgroundColor = .clear
        sceneView.isOpaque = false
        sceneView.isUserInteractionEnabled = false
        sceneView.autoenablesDefaultLighting = false
        sceneView.antialiasingMode = .multisampling4X
        sceneView.rendersContinuously = false
        sceneView.preferredFramesPerSecond = 60
    }

    private func configureSceneHierarchy() {
        // Perspective camera matching Apple Maps 3D projection
        let camera = SCNCamera()
        camera.fieldOfView = 30.0
        camera.zNear = 1.0
        camera.zFar = 1800.0
        camera.usesOrthographicProjection = false
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        sceneView.pointOfView = cameraNode

        // Ambient + directional sun lighting (Day / Night PBR)
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 650
        ambient.color = UIColor.white
        ambientLightNode.light = ambient
        scene.rootNode.addChildNode(ambientLightNode)

        let sun = SCNLight()
        sun.type = .directional
        sun.intensity = 900
        sun.color = UIColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1.0)
        sun.castsShadow = false
        sunLightNode.light = sun
        sunLightNode.eulerAngles = SCNVector3(-Float.pi / 3.0, Float.pi / 4.0, 0)
        scene.rootNode.addChildNode(sunLightNode)

        scene.rootNode.addChildNode(urbanStructuresRoot)
        scene.rootNode.addChildNode(dynamicGuidanceRoot)
        scene.rootNode.addChildNode(dynamicSignsRoot)

        egoChevronNode.isHidden = true
        scene.rootNode.addChildNode(egoChevronNode)
    }

    /// Attaches `sceneView` directly above `mapView` inside `containerView` with full-bleed constraints.
    func attach(to containerView: UIView, above targetMapView: MKMapView) {
        self.mapView = targetMapView
        if sceneView.superview == nil {
            containerView.insertSubview(sceneView, aboveSubview: targetMapView)
            NSLayoutConstraint.activate([
                sceneView.topAnchor.constraint(equalTo: targetMapView.topAnchor),
                sceneView.leadingAnchor.constraint(equalTo: targetMapView.leadingAnchor),
                sceneView.trailingAnchor.constraint(equalTo: targetMapView.trailingAnchor),
                sceneView.bottomAnchor.constraint(equalTo: targetMapView.bottomAnchor)
            ])
        }
        startSync()
    }

    func startSync() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        }
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopSync() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func setVisible(_ visible: Bool) {
        sceneView.isHidden = !visible
        if visible {
            startSync()
        } else {
            stopSync()
        }
    }

    func applyTheme(isDark: Bool) {
        isDarkTheme = isDark
        ambientLightNode.light?.intensity = isDark ? 420 : 680
        ambientLightNode.light?.color = isDark
            ? UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0)
            : UIColor.white
        sunLightNode.light?.intensity = isDark ? 520 : 950
        sunLightNode.light?.color = isDark
            ? UIColor(red: 186/255, green: 230/255, blue: 253/255, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.98, blue: 0.94, alpha: 1.0)
        // Force structure & ribbon theme refresh on next update
        lastStructureSignature = 0
        lastGuidanceRebuildTime = 0
    }

    // MARK: - Telemetry & Route Ingestion

    func update(
        snapshot: TelemetrySnapshot,
        routePolyline: MKPolyline?,
        isNavigating: Bool
    ) {
        guard !sceneView.isHidden else { return }

        let egoCoord = snapshot.snappedCoordinate ?? snapshot.currentLocation?.coordinate
        if let ego = egoCoord {
            if projection.reanchorIfNeeded(to: ego) {
                lastStructureSignature = 0
                lastSignSignature = ""
                lastGuidanceRebuildTime = 0
            }
            let localEgo = projection.project(ego, altitude: 0.0)
            latestEgoLocalPos = localEgo
            egoChevronNode.isHidden = !isNavigating
            if isNavigating {
                egoChevronNode.position = localEgo
                // courseDeg: 0 = North (-Z), 90 = East (+X) -> SceneKit yaw is -courseRad
                let yawRad = -Float(snapshot.courseDeg * .pi / 180.0)
                egoChevronNode.eulerAngles = SCNVector3(0, yawRad, 0)
            }
        } else {
            egoChevronNode.isHidden = true
        }

        // 1. Update rich emerald-green lane-hugging guidance ribbon
        let now = CACurrentMediaTime()
        if isNavigating, let poly = routePolyline, let ego = egoCoord {
            if now - lastGuidanceRebuildTime >= 0.35 {
                lastGuidanceRebuildTime = now
                rebuildGuidanceRibbon(polyline: poly, egoCoord: ego, snapshot: snapshot)
            }
        } else if guidanceRibbonNode != nil {
            guidanceRibbonNode?.removeFromParentNode()
            guidanceRibbonNode = nil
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

        guidanceRibbonNode?.removeFromParentNode()
        if let node = LV3DAssetFactory.makeGuidanceRibbonNode(points: points, width: 1.65, isDark: isDarkTheme) {
            dynamicGuidanceRoot.addChildNode(node)
            guidanceRibbonNode = node
        } else {
            guidanceRibbonNode = nil
        }
    }

    private func rebuildRoadsideSignsIfNeeded(snapshot: TelemetrySnapshot, egoCoord: CLLocationCoordinate2D) {
        let speedLimit = snapshot.speedLimitKmh
        let hasGantry = !snapshot.detectedGantryBoards.isEmpty
        let headingBucket = Int((snapshot.courseDeg / 15.0).rounded())
        let sig = "\(speedLimit)_\(hasGantry)_\(snapshot.autoLaneCount)_\(headingBucket)"
        guard sig != lastSignSignature else { return }
        lastSignSignature = sig

        dynamicSignsRoot.childNodes.forEach { $0.removeFromParentNode() }

        let egoLocal = projection.project(egoCoord, altitude: 0.0)
        let headingRad = Float(snapshot.courseDeg * .pi / 180.0)
        // Forward unit vector in (+X East, -Z North): (sin(h), -cos(h))
        let fx = sin(headingRad)
        let fz = -cos(headingRad)
        // Right sidewalk unit vector: (cos(h), sin(h))
        let rx = cos(headingRad)
        let rz = sin(headingRad)

        let halfRoadW = max(5.2, Float(max(2, snapshot.autoLaneCount)) * 1.75 + 1.4)

        // Right-side P.127 speed limit sign 38m ahead on the right sidewalk facing driver
        let speedSignPos = SCNVector3(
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
        dynamicSignsRoot.addChildNode(LV3DAssetFactory.makeRoadsideSignNode(placement: speedPlacement))

        // Right-side R.412 lane allocation sign 68m ahead on the right sidewalk facing driver
        let laneSignPos = SCNVector3(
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
        dynamicSignsRoot.addChildNode(LV3DAssetFactory.makeRoadsideSignNode(placement: lanePlacement))

        // Optional overhead gantry if AI Vision detected a gantry board
        if let gantry = snapshot.detectedGantryBoards.first {
            let gantryNode = LV3DAssetFactory.makeOverheadGantryNode(
                spanMeters: halfRoadW * 2.0,
                title: gantry.title,
                isExpressway: false
            )
            gantryNode.position = SCNVector3(egoLocal.x + fx * 85.0, 0.0, egoLocal.z + fz * 85.0)
            gantryNode.eulerAngles = SCNVector3(0, -headingRad, 0)
            dynamicSignsRoot.addChildNode(gantryNode)
        }
    }

    private func rebuildUrbanStructuresIfNeeded(snapshot: TelemetrySnapshot, egoCoord: CLLocationCoordinate2D?) {
        let sig = snapshot.osmRoadGeometries.count ^ (snapshot.osmAreaPolygons.count << 8) ^ (isDarkTheme ? 1 : 0)
        guard sig != lastStructureSignature else { return }
        lastStructureSignature = sig

        urbanStructuresRoot.childNodes.forEach { $0.removeFromParentNode() }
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
                if let seg = LV3DAssetFactory.makeOverpassSegmentNode(from: a, to: b, width: roadW, isDark: isDarkTheme) {
                    urbanStructuresRoot.addChildNode(seg)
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
            if let bNode = LV3DAssetFactory.makeExtrudedBuildingNode(
                vertices: verts,
                heightMeters: Float(area.heightMeters),
                isDark: isDarkTheme
            ) {
                urbanStructuresRoot.addChildNode(bNode)
                bldgCount += 1
            }
        }
    }

    // MARK: - 60/120Hz MKMapCamera Sync + X-Ray Fade (< 30m) + Chevron Scroll

    @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard let map = mapView, !sceneView.isHidden else { return }
        let cam = map.camera

        // Hide 3D overlay smoothly when zoomed out into macro overview mode
        let camDist = cam.centerCoordinateDistance
        let shouldShow3D = camDist > 1.0 && camDist <= maxVisibleCameraDistanceM
        if sceneView.alpha < 0.01 && !shouldShow3D { return }
        sceneView.alpha = shouldShow3D ? 1.0 : 0.0
        guard shouldShow3D else { return }

        // Synchronize SceneKit camera 1:1 with MKMapView.camera
        let centerLocal = projection.project(cam.centerCoordinate, altitude: 0.0)
        let pitchRad = Float(cam.pitch * .pi / 180.0)
        let headingRad = Float(cam.heading * .pi / 180.0)
        let dist = Float(camDist)

        // Camera offset from target in SceneKit (+X East, +Y Up, -Z North)
        let horiz = dist * sin(pitchRad)
        let camY = max(2.0, dist * cos(pitchRad))
        let camX = centerLocal.x - horiz * sin(headingRad)
        let camZ = centerLocal.z + horiz * cos(headingRad)

        cameraNode.position = SCNVector3(camX, camY, camZ)
        cameraNode.look(at: centerLocal, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))

        // Animate chevron scroll along the emerald-green guidance ribbon
        let dt = lastFrameTimestamp > 0 ? min(0.05, link.timestamp - lastFrameTimestamp) : (1.0 / 60.0)
        lastFrameTimestamp = link.timestamp
        if let ribbonMat = guidanceRibbonNode?.geometry?.firstMaterial {
            chevronScrollPhase = (chevronScrollPhase - Float(dt) * 1.45).truncatingRemainder(dividingBy: 1.0)
            ribbonMat.diffuse.contentsTransform = SCNMatrix4MakeTranslation(0, chevronScrollPhase, 0)
        }

        // X-Ray translucency (< 30m) on overhead overpasses & gantries so vehicle is never occluded
        for child in urbanStructuresRoot.childNodes where child.name?.hasPrefix("LV3D_Overhead_") == true {
            let d = hypot(child.position.x - latestEgoLocalPos.x, child.position.z - latestEgoLocalPos.z)
            child.opacity = (d < 30.0) ? 0.28 : 1.0
        }
        for child in dynamicSignsRoot.childNodes where child.name?.hasPrefix("LV3D_Overhead_") == true {
            let d = hypot(child.position.x - latestEgoLocalPos.x, child.position.z - latestEgoLocalPos.z)
            child.opacity = (d < 30.0) ? 0.30 : 1.0
        }
    }
}
