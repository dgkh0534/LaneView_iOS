import UIKit
import MapKit
import RealityKit
import CoreLocation
import QuartzCore
import simd

// MARK: - Full-Map 60/120Hz RealityKit 3D World Controller Synced 1:1 to MKMapView

/// Renders a complete, self-contained 3D RealityKit map world layered directly above `MKMapView`
/// with zero touch interception (`arView.isUserInteractionEnabled = false`).
/// Covers 100% of old Apple Maps within street & district 3D range (`<= 2350m`) with:
/// - Matte 3D terrain ground + glossy PBR rivers/lakes + emerald parks
/// - Smooth soft light-gray 3D roads framed by raised 3D concrete sidewalk curbs (`viền giả lập lề đường`)
/// - Laser-crisp non-overlapping lane dashes, stop bars, setback crosswalks & compact muted 3D arrows
/// - Smoothly ramped 3D bridges/overpasses (`< 30m` X-Ray translucency) & sunken 3D tunnel portals
/// - True upright 3D traffic light masts, twin-curb 3D space-truss gantries & dual-side QCVN 3D signposts
/// - Batched 3D extruded urban city blocks + 31 bespoke 3D Vietnamese Landmarks (`Danh lam thắng cảnh VN 3D`)
final class LaneView3DOverlayController: NSObject {

    let arView: ARView
    private weak var mapView: MKMapView?
    private let rootAnchor = AnchorEntity(world: .zero)
    private let cameraEntity = PerspectiveCamera()
    private let sunLight = DirectionalLight()
    private let fillLight = DirectionalLight()

    private let mapWorldBatchRoot = Entity()
    private let bridgesAndLandmarksRoot = Entity()
    private let streetFurnitureRoot = Entity()
    private let dynamicGuidanceRoot = Entity()
    private let egoChevronEntity: Entity
    private let destinationPinEntity: Entity
    private let tappedPinEntity: Entity
    private var guidanceRibbonEntity: ModelEntity?
    private var billboardPlaques: [Entity] = []

    private var projection: LV3DENUProjection
    private var displayLink: CADisplayLink?
    private var isDarkTheme: Bool = false
    private var chevronScrollPhase: Float = 0.0
    private var lastFrameTimestamp: CFTimeInterval = 0.0
    private var lastChevronMatUpdate: CFTimeInterval = 0.0

    // Smart diffing state so static 3D tile meshes only rebuild on tile arrival, theme flip, or ~220m viewport shift
    private var latestSnapshot: TelemetrySnapshot = TelemetrySnapshot()
    private var latestRoutePolyline: MKPolyline? = nil
    private var latestIsNavigating: Bool = false
    private var latestDestinationCoord: CLLocationCoordinate2D? = nil
    private var latestTappedCoord: CLLocationCoordinate2D? = nil
    private var lastWorldSignature: String = ""
    private var lastFurnitureSignature: String = ""
    private var lastWorldCenterCoord: CLLocationCoordinate2D? = nil
    private var lastGuidanceRebuildTime: CFTimeInterval = 0.0
    private var latestEgoLocalPos: SIMD3<Float> = .zero
    private var hasCommitted3DWorld: Bool = false

    /// Full-3D RealityKit map renders across street & district zoom (`<= 1850m` opaque, `1850m..2350m` smooth cross-fade).
    private let fadeStartDistanceM: CLLocationDistance = 1850.0
    private let fadeEndDistanceM: CLLocationDistance = 2350.0

    /// True whenever the RealityKit 3D world is actively covering the map canvas.
    var isCoveringMapIn3D: Bool {
        !arView.isHidden && hasCommitted3DWorld && arView.alpha > 0.75
    }

    init(mapView: MKMapView, initialOrigin: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 10.8482, longitude: 106.7718)) {
        self.mapView = mapView
        self.projection = LV3DENUProjection(origin: initialOrigin)
        self.arView = ARView(frame: mapView.bounds, cameraMode: .nonAR, automaticallyConfigureSession: false)
        self.egoChevronEntity = LV3DAssetFactory.makeVehicleChevronEntity()
        self.destinationPinEntity = LV3DAssetFactory.makePinBeaconEntity(isDestination: true)
        self.tappedPinEntity = LV3DAssetFactory.makePinBeaconEntity(isDestination: false)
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
        // Perspective camera matched 1:1 to MKMapView 3D vertical FOV (~30°) with extended 4.8km horizon clip
        cameraEntity.camera.fieldOfViewInDegrees = 30.0
        cameraEntity.camera.near = 1.0
        cameraEntity.camera.far = 4800.0
        rootAnchor.addChild(cameraEntity)

        // Primary sun + soft opposite sky fill light (Day / Night PBR)
        sunLight.light.intensity = 1850
        sunLight.light.color = UIColor(red: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
        sunLight.look(at: .zero, from: SIMD3<Float>(48, 92, 52), relativeTo: nil)
        rootAnchor.addChild(sunLight)

        fillLight.light.intensity = 820
        fillLight.light.color = UIColor(red: 219/255, green: 234/255, blue: 254/255, alpha: 1.0)
        fillLight.look(at: .zero, from: SIMD3<Float>(-48, 56, -42), relativeTo: nil)
        rootAnchor.addChild(fillLight)

        rootAnchor.addChild(mapWorldBatchRoot)
        rootAnchor.addChild(bridgesAndLandmarksRoot)
        rootAnchor.addChild(dynamicGuidanceRoot)
        rootAnchor.addChild(streetFurnitureRoot)

        egoChevronEntity.isEnabled = false
        rootAnchor.addChild(egoChevronEntity)

        destinationPinEntity.isEnabled = false
        rootAnchor.addChild(destinationPinEntity)

        tappedPinEntity.isEnabled = false
        rootAnchor.addChild(tappedPinEntity)

        arView.scene.addAnchor(rootAnchor)
    }

    /// Attaches `arView` directly above `mapView` inside `containerView` so all HUD buttons & sheets stay on top.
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
        guard isDarkTheme != isDark || lastWorldSignature.isEmpty else { return }
        isDarkTheme = isDark
        sunLight.light.intensity = isDark ? 1050 : 1880
        sunLight.light.color = isDark
            ? UIColor(red: 196/255, green: 230/255, blue: 253/255, alpha: 1.0)
            : UIColor(red: 1.0, green: 0.98, blue: 0.95, alpha: 1.0)
        fillLight.light.intensity = isDark ? 560 : 840
        fillLight.light.color = isDark
            ? UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 1.0)
            : UIColor(red: 219/255, green: 234/255, blue: 254/255, alpha: 1.0)
        if hasCommitted3DWorld {
            arView.environment.background = .color(LV3DAssetFactory.studioTerrainUIColor(isDark: isDark))
        }
        lastWorldSignature = ""
        lastFurnitureSignature = ""
        lastGuidanceRebuildTime = 0
        rebuildAllIfNeeded()
    }

    // MARK: - Telemetry, Viewport & Route Ingestion

    func update(
        snapshot: TelemetrySnapshot,
        routePolyline: MKPolyline?,
        isNavigating: Bool,
        destinationCoord: CLLocationCoordinate2D? = nil,
        tappedCoord: CLLocationCoordinate2D? = nil
    ) {
        latestSnapshot = snapshot
        latestRoutePolyline = routePolyline
        latestIsNavigating = isNavigating
        latestDestinationCoord = destinationCoord
        latestTappedCoord = tappedCoord
        guard !arView.isHidden else { return }

        let camCenter = mapView?.camera.centerCoordinate
            ?? snapshot.snappedCoordinate
            ?? snapshot.currentLocation?.coordinate
            ?? projection.origin

        if projection.reanchorIfNeeded(to: camCenter) {
            lastWorldSignature = ""
            lastFurnitureSignature = ""
            lastGuidanceRebuildTime = 0
        }

        // Always show 3D Ego Vehicle puck at live snapped/GPS coordinate (both free-driving & active navigation!)
        if let ego = snapshot.snappedCoordinate ?? snapshot.currentLocation?.coordinate {
            let localEgo = projection.project(ego, altitude: 0.068)
            latestEgoLocalPos = localEgo
            let withinLocalScene = hypot(localEgo.x, localEgo.z) < 3500.0
            egoChevronEntity.isEnabled = withinLocalScene
            if withinLocalScene {
                egoChevronEntity.position = localEgo
                let yawRad = -Float(snapshot.courseDeg * .pi / 180.0)
                egoChevronEntity.orientation = simd_quatf(angle: yawRad, axis: SIMD3<Float>(0, 1, 0))
            }
        } else {
            egoChevronEntity.isEnabled = false
        }

        syncPinEntities()
        rebuildAllIfNeeded()
    }

    private func syncPinEntities() {
        if let dest = latestDestinationCoord {
            let p = projection.project(dest, altitude: 0.068)
            let near = hypot(p.x, p.z) < 4200.0
            destinationPinEntity.isEnabled = near
            if near { destinationPinEntity.position = p }
        } else {
            destinationPinEntity.isEnabled = false
        }

        if let tap = latestTappedCoord {
            let p = projection.project(tap, altitude: 0.068)
            let near = hypot(p.x, p.z) < 4200.0
            tappedPinEntity.isEnabled = near
            if near { tappedPinEntity.position = p }
        } else {
            tappedPinEntity.isEnabled = false
        }
    }

    private func rebuildAllIfNeeded() {
        guard !arView.isHidden else { return }
        let snapshot = latestSnapshot
        let camCenter = mapView?.camera.centerCoordinate
            ?? snapshot.snappedCoordinate
            ?? snapshot.currentLocation?.coordinate
            ?? projection.origin

        let hasWorldData = !snapshot.hdTiles.isEmpty || (latestRoutePolyline != nil)
        if !hasWorldData {
            if hasCommitted3DWorld {
                hasCommitted3DWorld = false
                arView.environment.background = .color(.clear)
            }
            return
        }

        // Check if viewport panned > 220m since last mesh build
        let pannedFar: Bool = {
            guard let prevC = lastWorldCenterCoord else { return true }
            let d = CLLocation(latitude: prevC.latitude, longitude: prevC.longitude)
                .distance(from: CLLocation(latitude: camCenter.latitude, longitude: camCenter.longitude))
            return d >= 220.0
        }()

        let worldSig = "\(snapshot.hdTileRevision)_\(snapshot.hdTiles.count)_\(isDarkTheme ? 1 : 0)"
        if pannedFar || worldSig != lastWorldSignature {
            lastWorldSignature = worldSig
            lastWorldCenterCoord = camCenter
            rebuildFullMap3DWorld(snapshot: snapshot, centerCoord: camCenter)
        }

        let lightKey = snapshot.aiTrafficLightState ?? "G"
        let aiGantryKey = snapshot.detectedGantryBoards.first?.title ?? ""
        let furnSig = "\(worldSig)_\(lightKey)_\(aiGantryKey)_\(pannedFar ? Int(camCenter.latitude * 10000) : 0)"
        if pannedFar || furnSig != lastFurnitureSignature {
            lastFurnitureSignature = furnSig
            rebuild3DStreetFurniture(snapshot: snapshot, centerCoord: camCenter)
        }

        // Update 3D emerald-green lane-hugging guidance ribbon whenever a route polyline is active
        let now = CACurrentMediaTime()
        if let poly = latestRoutePolyline {
            let ribbonAnchor = snapshot.snappedCoordinate ?? snapshot.currentLocation?.coordinate ?? camCenter
            if now - lastGuidanceRebuildTime >= 0.32 {
                lastGuidanceRebuildTime = now
                rebuildGuidanceRibbon(polyline: poly, anchorCoord: ribbonAnchor, snapshot: snapshot)
            }
        } else if let ribbon = guidanceRibbonEntity {
            ribbon.removeFromParent()
            guidanceRibbonEntity = nil
        }
    }

    // MARK: - Full-Map 3D Terrain, Curbs, Soft-Gray Roads, Markings, Bridges, Buildings & VN Landmarks

    private func rebuildFullMap3DWorld(snapshot: TelemetrySnapshot, centerCoord: CLLocationCoordinate2D) {
        let centerLocal = projection.project(centerCoord, altitude: 0)

        var fallbackCoords: [CLLocationCoordinate2D] = []
        if snapshot.hdTiles.isEmpty, let poly = latestRoutePolyline, poly.pointCount >= 2 {
            let pts = poly.points()
            for i in 0..<min(poly.pointCount, 350) {
                fallbackCoords.append(pts[i].coordinate)
            }
        }

        // 1. Batched Ground World (Terrain + Water + Parks + 3D Curbs + Soft-Gray Roads + Markings + 3D Buildings)
        mapWorldBatchRoot.children.removeAll()
        let batchEntity = LV3DAssetFactory.makeFullMapWorldBatchEntity(
            tiles: snapshot.hdTiles,
            centerLocal: centerLocal,
            routeFallbackCoords: fallbackCoords,
            projection: projection,
            isDark: isDarkTheme,
            maxRadiusM: 1150.0
        )
        mapWorldBatchRoot.addChild(batchEntity)

        // 2. Smoothly Ramped 3D Bridges / Overpasses (`Cầu thật` with Piers & `< 30m` X-Ray Fade) + 31 Vietnam 3D Landmarks
        bridgesAndLandmarksRoot.children.removeAll()
        billboardPlaques.removeAll()

        var groundTouchPts: [SIMD3<Float>] = []
        for tile in snapshot.hdTiles {
            for s in tile.roadSurfaces where !s.isBridge && !s.isTunnel && s.layer == 0 && s.coordinates.count >= 2 {
                groundTouchPts.append(projection.project(s.coordinates[0], altitude: 0))
                groundTouchPts.append(projection.project(s.coordinates[s.coordinates.count - 1], altitude: 0))
            }
        }

        var seenBridgeIds = Set<Int64>()
        var bridgeCount = 0
        for tile in snapshot.hdTiles {
            for surf in tile.roadSurfaces where (surf.isBridge || surf.layer > 0) && surf.coordinates.count >= 2 {
                guard seenBridgeIds.insert(surf.roadId).inserted else { continue }
                if bridgeCount >= 28 { break }
                let mid = projection.project(surf.coordinates[surf.coordinates.count / 2], altitude: 0)
                guard hypot(mid.x - centerLocal.x, mid.z - centerLocal.z) <= 1050.0 else { continue }
                let bDivs = tile.laneDividers.filter { $0.roadId == surf.roadId && ($0.isBridge || $0.layer > 0) }
                if let bridgeEntity = LV3DAssetFactory.makeElevatedBridgeRoadEntity(
                    surface: surf,
                    dividers: bDivs,
                    groundTouchPoints: groundTouchPts,
                    projection: projection,
                    isDark: isDarkTheme
                ) {
                    bridgesAndLandmarksRoot.addChild(bridgeEntity)
                    bridgeCount += 1
                }
            }
        }

        // Instantiate any of the 31 Iconic Vietnamese 3D Landmarks within 1800m of viewport center!
        let centerLoc = CLLocation(latitude: centerCoord.latitude, longitude: centerCoord.longitude)
        for lm in Vietnam3DLandmarks.all {
            let d = centerLoc.distance(from: CLLocation(latitude: lm.latitude, longitude: lm.longitude))
            guard d <= 1850.0 else { continue }
            let lmEntity = Vietnam3DLandmarks.makeRealityKitEntity(for: lm, projection: projection, isDark: isDarkTheme)
            for child in lmEntity.children where child.name == "LV3D_Billboard" {
                billboardPlaques.append(child)
            }
            bridgesAndLandmarksRoot.addChild(lmEntity)
        }

        if !hasCommitted3DWorld {
            hasCommitted3DWorld = true
        }
        arView.environment.background = .color(LV3DAssetFactory.studioTerrainUIColor(isDark: isDarkTheme))
    }

    // MARK: - True Standing 3D Traffic Lights, Twin-Curb 3D Space-Truss Gantries, Dual-Side 3D Signs & Street Labels

    private func rebuild3DStreetFurniture(snapshot: TelemetrySnapshot, centerCoord: CLLocationCoordinate2D) {
        streetFurnitureRoot.children.removeAll()
        let centerLocal = projection.project(centerCoord, altitude: 0)

        var seenSignalIds = Set<Int64>()
        var seenGantryIds = Set<String>()
        var seenSignIds = Set<String>()
        var seenLabelIds = Set<String>()

        var signalItems: [(cw: PrecomputedCrosswalk, pos: SIMD3<Float>, dist: Float)] = []
        var gantryItems: [(g: PrecomputedMapGantry, dist: Float)] = []
        var signItems: [(s: PrecomputedMapSign, pos: SIMD3<Float>, dist: Float)] = []
        var labelItems: [(l: PrecomputedRoadLabel, dist: Float)] = []

        for tile in snapshot.hdTiles {
            for cw in tile.crosswalks where cw.isTrafficSignal && !cw.isBridge && seenSignalIds.insert(cw.id).inserted {
                let p = projection.project(cw.coordinate, altitude: 0.068)
                let d = hypot(p.x - centerLocal.x, p.z - centerLocal.z)
                if d <= 520.0 { signalItems.append((cw, p, d)) }
            }
            for g in tile.mapGantries where seenGantryIds.insert(g.id).inserted {
                let p = projection.project(g.centerCoord, altitude: 0)
                let d = hypot(p.x - centerLocal.x, p.z - centerLocal.z)
                if d <= 680.0 { gantryItems.append((g, d)) }
            }
            for s in tile.mapSigns where !s.isBridge && seenSignIds.insert(s.id).inserted {
                let p = projection.project(s.coordinate, altitude: 0.068)
                let d = hypot(p.x - centerLocal.x, p.z - centerLocal.z)
                if d <= 440.0 { signItems.append((s, p, d)) }
            }
            for l in tile.roadLabels where !l.isBridge && seenLabelIds.insert("\(l.roadId)_\(l.text)").inserted {
                let p = projection.project(l.coordinate, altitude: 0)
                let d = hypot(p.x - centerLocal.x, p.z - centerLocal.z)
                if d <= 640.0 { labelItems.append((l, d)) }
            }
        }

        signalItems.sort { $0.dist < $1.dist }
        gantryItems.sort { $0.dist < $1.dist }
        signItems.sort {
            if $0.s.priority != $1.s.priority { return $0.s.priority > $1.s.priority }
            return $0.dist < $1.dist
        }
        labelItems.sort { $0.dist < $1.dist }

        // 1. Standing 3D Cantilever Traffic Light Masts on BOTH curbs (`Trụ đèn giao thông 3D`)
        for item in signalItems.prefix(24) {
            let sigEntity = LV3DAssetFactory.makeTrafficLightIntersectionEntity(
                position: item.pos,
                trafficHeadingDeg: item.cw.tangentDeg,
                roadWidthM: item.cw.roadWidthM,
                isOneWay: item.cw.isOneWay,
                activeLightState: snapshot.aiTrafficLightState
            )
            streetFurnitureRoot.addChild(sigEntity)
        }

        // 2. Twin-Curb 3D Space-Truss Overhead Gantries (`Giá long môn 3D`)
        for item in gantryItems.prefix(12) {
            let gEntity = LV3DAssetFactory.makeAnchoredGantryEntity(gantry: item.g, projection: projection)
            streetFurnitureRoot.addChild(gEntity)
        }

        // Live AI Vision detected gantry board ahead (if not already covered by a map gantry within 45m)
        if let aiGantry = snapshot.detectedGantryBoards.first,
           let ego = snapshot.snappedCoordinate ?? snapshot.currentLocation?.coordinate {
            let egoLocal = projection.project(ego, altitude: 0)
            let hRad = Float(snapshot.courseDeg * .pi / 180.0)
            let aheadPos = SIMD3<Float>(egoLocal.x + sin(hRad) * 65.0, 0, egoLocal.z - cos(hRad) * 65.0)
            let span = max(10.5, Float(max(2, snapshot.autoLaneCount)) * 3.2 + 2.4)
            let liveGantry = LV3DAssetFactory.makeOverheadGantryEntity(
                spanMeters: span,
                title: aiGantry.title,
                laneTokens: snapshot.osmTurnLanes,
                isExpressway: false
            )
            liveGantry.position = aheadPos
            liveGantry.orientation = simd_quatf(angle: -hRad, axis: SIMD3<Float>(0, 1, 0))
            streetFurnitureRoot.addChild(liveGantry)
        }

        // 3. Dual-Side Standing 3D QCVN 41:2019 Traffic Signposts (`Cột biển báo 3D ở 2 bên đường`)
        for item in signItems.prefix(56) {
            let placement = LV3DRoadSideSignPlacement(
                id: item.s.id,
                kind: LV3DSignKind.fromMapSign(item.s.kind),
                position: item.pos,
                trafficHeadingRad: Float(item.s.facingHeadingDeg * .pi / 180.0)
            )
            streetFurnitureRoot.addChild(LV3DAssetFactory.makeRoadsideSignEntity(placement: placement))
        }

        // 4. Crisp 3D Floating Street-Name Plates
        for item in labelItems.prefix(26) {
            if let lblEntity = LV3DAssetFactory.makeRoadLabelEntity(label: item.l, projection: projection, isDark: isDarkTheme) {
                streetFurnitureRoot.addChild(lblEntity)
            }
        }
    }

    // MARK: - 3D Emerald-Green Lane-Hugging Guidance Ribbon

    private func rebuildGuidanceRibbon(
        polyline: MKPolyline,
        anchorCoord: CLLocationCoordinate2D,
        snapshot: TelemetrySnapshot
    ) {
        // `activeRoutePolyline` in PhoneViewController is already Viterbi lane-snapped onto individual HD lane centerlines!
        // Clip a smooth 3D window [-12m .. +460m] around `anchorCoord` at `y = 0.13m` above the `0.068m` asphalt.
        let count = polyline.pointCount
        guard count >= 2 else { return }
        let rawPts = polyline.points()

        var projected: [SIMD3<Float>] = []
        projected.reserveCapacity(count)
        for i in 0..<count {
            projected.append(projection.project(rawPts[i].coordinate, altitude: 0.135))
        }

        let egoLocal = projection.project(anchorCoord, altitude: 0.135)
        var bestSeg = 0
        var bestT: Float = 0
        var bestDistSq: Float = .greatestFiniteMagnitude
        for i in 0..<(projected.count - 1) {
            let a = projected[i], b = projected[i + 1]
            let abx = b.x - a.x, abz = b.z - a.z
            let lenSq = abx * abx + abz * abz
            guard lenSq > 1e-4 else { continue }
            let t = max(0, min(1, ((egoLocal.x - a.x) * abx + (egoLocal.z - a.z) * abz) / lenSq))
            let px = a.x + abx * t, pz = a.z + abz * t
            let dSq = (egoLocal.x - px) * (egoLocal.x - px) + (egoLocal.z - pz) * (egoLocal.z - pz)
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestSeg = i
                bestT = t
            }
        }

        let points: [SIMD3<Float>]
        if snapshot.hdTiles.isEmpty {
            let maneuver: LV3DManeuverDirection = snapshot.navTurnDirection < 0 ? .left : (snapshot.navTurnDirection > 0 ? .right : .straight)
            points = LV3DLaneRibbonSolver.buildLaneHuggingPoints(
                polyline: polyline,
                egoCoord: anchorCoord,
                projection: projection,
                laneCount: snapshot.visualLaneCount ?? snapshot.autoLaneCount,
                isOneWay: false,
                maneuver: maneuver,
                distanceToManeuverM: snapshot.navTurnDistanceMeters.map { Double($0) },
                maxAheadM: 380.0
            )
        } else {
            var ribbonPts: [SIMD3<Float>] = []
            let startA = projected[bestSeg], startB = projected[bestSeg + 1]
            var cursor = SIMD3<Float>(
                startA.x + (startB.x - startA.x) * bestT,
                0.135,
                startA.z + (startB.z - startA.z) * bestT
            )
            ribbonPts.append(cursor)
            var traveled: Float = 0
            var idx = bestSeg
            let maxWindowM: Float = 520.0
            while idx < projected.count - 1 && traveled < maxWindowM {
                let nxt = projected[idx + 1]
                let dx = nxt.x - cursor.x, dz = nxt.z - cursor.z
                let segLen = hypot(dx, dz)
                if segLen < 0.35 { idx += 1; continue }
                let step = min(segLen, maxWindowM - traveled)
                let subs = max(1, Int(ceil(step / 4.0)))
                for s in 1...subs {
                    let frac = (Float(s) / Float(subs)) * (step / segLen)
                    ribbonPts.append(SIMD3<Float>(cursor.x + dx * frac, 0.135, cursor.z + dz * frac))
                }
                traveled += step
                cursor = nxt
                idx += 1
            }
            points = ribbonPts
        }

        guidanceRibbonEntity?.removeFromParent()
        if let entity = LV3DAssetFactory.makeGuidanceRibbonEntity(points: points, width: 1.72, isDark: isDarkTheme) {
            dynamicGuidanceRoot.addChild(entity)
            guidanceRibbonEntity = entity
        } else {
            guidanceRibbonEntity = nil
        }
    }

    // MARK: - 60/120Hz MKMapCamera Sync + Pan Streaming + X-Ray Fade (< 30m) + Chevron Scroll

    @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard let map = mapView, !arView.isHidden else { return }
        let cam = map.camera

        let camDist = cam.centerCoordinateDistance
        let targetAlpha: CGFloat
        if !hasCommitted3DWorld || camDist <= 1.0 || camDist >= fadeEndDistanceM {
            targetAlpha = 0.0
        } else if camDist <= fadeStartDistanceM {
            targetAlpha = 1.0
        } else {
            targetAlpha = CGFloat((fadeEndDistanceM - camDist) / (fadeEndDistanceM - fadeStartDistanceM))
        }

        if arView.alpha < 0.01 && targetAlpha < 0.01 { return }
        if abs(arView.alpha - targetAlpha) > 0.005 {
            arView.alpha = targetAlpha
        }
        guard targetAlpha >= 0.01 else { return }

        // If user pans the map while stationary, re-anchor & stream 3D world around new camera center smoothly!
        if let prevC = lastWorldCenterCoord {
            let dLat = abs(cam.centerCoordinate.latitude - prevC.latitude)
            let dLon = abs(cam.centerCoordinate.longitude - prevC.longitude)
            if (dLat + dLon) > 0.0024 { // ~250m pan
                if projection.reanchorIfNeeded(to: cam.centerCoordinate) {
                    lastWorldSignature = ""
                    lastFurnitureSignature = ""
                    lastGuidanceRebuildTime = 0
                    syncPinEntities()
                }
                rebuildAllIfNeeded()
            }
        }

        // Synchronize RealityKit PerspectiveCamera 1:1 with MKMapView.camera (zero Gimbal Lock across 0..85° pitch!)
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
        let camPos = SIMD3<Float>(camX, camY, camZ)
        let camUp = SIMD3<Float>(cosP * sinH, sinP, -cosP * cosH)

        cameraEntity.look(
            at: centerLocal,
            from: camPos,
            upVector: camUp,
            relativeTo: nil
        )

        // Keep 3D Landmark floating plaques facing the live camera cleanly from any 360° map rotation
        let camWorldQuat = simd_quatf(angle: -headingRad, axis: SIMD3<Float>(0, 1, 0))
        for plaque in billboardPlaques {
            plaque.setOrientation(camWorldQuat, relativeTo: nil)
        }

        // Throttled 24Hz animated chevron scroll along the emerald-green 3D guidance ribbon
        let dt = lastFrameTimestamp > 0 ? min(0.05, link.timestamp - lastFrameTimestamp) : (1.0 / 60.0)
        lastFrameTimestamp = link.timestamp
        if (link.timestamp - lastChevronMatUpdate) >= 0.042,
           let ribbon = guidanceRibbonEntity,
           var unlit = ribbon.model?.materials.first as? UnlitMaterial {
            let scrollDt = lastChevronMatUpdate > 0 ? min(0.12, link.timestamp - lastChevronMatUpdate) : dt
            lastChevronMatUpdate = link.timestamp
            chevronScrollPhase = (chevronScrollPhase - Float(scrollDt) * 1.45).truncatingRemainder(dividingBy: 1.0)
            unlit.textureCoordinateTransform = .init(offset: SIMD2<Float>(0, chevronScrollPhase), scale: SIMD2<Float>(1, 1))
            ribbon.model?.materials = [unlit]
        }

        // Diff-checked iOS 18+ OpacityComponent X-Ray translucency (< 30m) on overhead 3D bridges & gantries!
        let refPos = egoChevronEntity.isEnabled ? latestEgoLocalPos : centerLocal
        for child in bridgesAndLandmarksRoot.children where child.name.hasPrefix("LV3D_Overhead_") {
            let d = hypot(child.position.x - refPos.x, child.position.z - refPos.z)
            let want: Float = (d < 32.0) ? 0.30 : 1.0
            let cur = child.components[OpacityComponent.self]?.opacity ?? 1.0
            if abs(cur - want) > 0.01 {
                child.components.set(OpacityComponent(opacity: want))
            }
        }
        for child in streetFurnitureRoot.children where child.name.hasPrefix("LV3D_Overhead_") {
            let d = hypot(child.position.x - refPos.x, child.position.z - refPos.z)
            let want: Float = (d < 30.0) ? 0.32 : 1.0
            let cur = child.components[OpacityComponent.self]?.opacity ?? 1.0
            if abs(cur - want) > 0.01 {
                child.components.set(OpacityComponent(opacity: want))
            }
        }
    }
}
