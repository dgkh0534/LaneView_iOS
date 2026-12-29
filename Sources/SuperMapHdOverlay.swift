import UIKit
import MapKit
import CoreLocation
import CoreText

// MARK: - GOFA SuperMap HD Persistent World Overlay (Zero-Flicker Incremental Z15 Tile Stream)
/// Persistent `MKMapRect.world` lane-level vector overlay backed by complete Slippy Map Z15 tiles.
/// Kept permanently attached to `MKMapView` and updated in-place via `update(...)` + `setNeedsDisplay(dirtyRect)`
/// so MapKit NEVER tears down its tile cache or blinks blank during GPS/Overpass updates!
final class SuperMapHdOverlay: NSObject, MKOverlay {
    struct SnapshotState {
        var tiles: [PrecomputedHdTile]
        var tileKeySet: Set<String>
        var isDarkMode: Bool
        var navTurnDirection: Int
        var navTurnDistanceMeters: Int?
        var userCoordinate: CLLocationCoordinate2D?
        var userCourseDeg: Double
        var version: Int
    }

    let boundingMapRect: MKMapRect = MKMapRect.world
    let coordinate: CLLocationCoordinate2D

    private let stateLock = NSLock()
    private var _state: SnapshotState

    init(
        tiles: [PrecomputedHdTile],
        isDarkMode: Bool,
        navTurnDirection: Int = 0,
        navTurnDistanceMeters: Int? = nil,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userCourseDeg: Double = 0
    ) {
        self.coordinate = userCoordinate ?? CLLocationCoordinate2D(latitude: 10.8231, longitude: 106.6297)
        self._state = SnapshotState(
            tiles: tiles,
            tileKeySet: Set(tiles.map { $0.tileKey }),
            isDarkMode: isDarkMode,
            navTurnDirection: navTurnDirection,
            navTurnDistanceMeters: navTurnDistanceMeters,
            userCoordinate: userCoordinate,
            userCourseDeg: userCourseDeg,
            version: 1
        )
        super.init()
    }

    func currentState() -> SnapshotState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    /// Atomically updates overlay state in-place and returns ONLY the `MKMapRect` that needs redrawing (`nil` if unchanged).
    func update(
        tiles: [PrecomputedHdTile],
        isDarkMode: Bool,
        navTurnDirection: Int,
        navTurnDistanceMeters: Int?,
        userCoordinate: CLLocationCoordinate2D?,
        userCourseDeg: Double
    ) -> MKMapRect? {
        let newKeySet = Set(tiles.map { $0.tileKey })
        let newGuideActive = (navTurnDirection != 0) && ((navTurnDistanceMeters ?? 999) <= 200)
        let newGuideBucket = newGuideActive ? "\(navTurnDirection)_\((navTurnDistanceMeters ?? 0) / 35)" : "0"

        stateLock.lock()
        let prev = _state
        let prevGuideActive = (prev.navTurnDirection != 0) && ((prev.navTurnDistanceMeters ?? 999) <= 200)
        let prevGuideBucket = prevGuideActive ? "\(prev.navTurnDirection)_\((prev.navTurnDistanceMeters ?? 0) / 35)" : "0"

        let keysIdentical = (newKeySet == prev.tileKeySet)
        let themeIdentical = (isDarkMode == prev.isDarkMode)
        let guideIdentical = (newGuideBucket == prevGuideBucket)

        if keysIdentical && themeIdentical && guideIdentical {
            // Keep latest user coordinate smoothly without invalidating rasterized map tiles
            _state.userCoordinate = userCoordinate
            _state.userCourseDeg = userCourseDeg
            stateLock.unlock()
            return nil
        }

        let nextVersion = prev.version + 1
        _state = SnapshotState(
            tiles: tiles,
            tileKeySet: newKeySet,
            isDarkMode: isDarkMode,
            navTurnDirection: navTurnDirection,
            navTurnDistanceMeters: navTurnDistanceMeters,
            userCoordinate: userCoordinate,
            userCourseDeg: userCourseDeg,
            version: nextVersion
        )
        stateLock.unlock()

        // Incremental dirty rect: if only new Z15 tiles streamed in (theme & guidance unchanged),
        // ONLY invalidate the newly added tiles so existing onscreen tiles NEVER flicker!
        if themeIdentical && guideIdentical && prev.tileKeySet.isSubset(of: newKeySet) {
            let addedTiles = tiles.filter { !prev.tileKeySet.contains($0.tileKey) }
            if let rect = Self.mapRect(for: addedTiles, padMeters: 160.0), !rect.isNull {
                return rect
            }
        }

        let unionTiles = tiles.isEmpty ? prev.tiles : tiles
        return Self.mapRect(for: unionTiles, padMeters: 220.0) ?? MKMapRect.world
    }

    private static func mapRect(for tiles: [PrecomputedHdTile], padMeters: Double) -> MKMapRect? {
        var unionRect = MKMapRect.null
        var refLat: Double = 10.8231
        var hasRef = false
        for t in tiles {
            for s in t.roadSurfaces {
                for c in s.coordinates {
                    if !hasRef { refLat = c.latitude; hasRef = true }
                    let pt = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude))
                    let r = MKMapRect(x: pt.x, y: pt.y, width: 0, height: 0)
                    unionRect = unionRect.isNull ? r : unionRect.union(r)
                }
            }
        }
        guard !unionRect.isNull else { return nil }
        let pad = MKMapPointsPerMeterAtLatitude(refLat) * padMeters
        return unionRect.insetBy(dx: -pad, dy: -pad)
    }
}

// MARK: - GOFA SuperMap HD 60 FPS Renderer (Zero-Flicker Cached Compilation & Multi-Zoom LOD)
final class SuperMapHdOverlayRenderer: MKOverlayRenderer {
    private let hdOverlay: SuperMapHdOverlay

    private struct RenderSurface {
        let mapPoints: [MKMapPoint]
        /// Convex 4-vertex quad strips `[L_0, L_1, R_1, R_0, ...]`
        let taperAsphaltQuads: [MKMapPoint]
        let taperCasingQuads: [MKMapPoint]
        let widthM: CGFloat
        let startRoundCapRadiusM: CGFloat
        let endRoundCapRadiusM: CGFloat
        let isMajor: Bool
        let layer: Int
        let isBridge: Bool
        let isTunnel: Bool
        let flatStartCap: Bool
        let flatEndCap: Bool
    }

    private struct RenderDivider {
        let mapPoints: [MKMapPoint]
        let kind: LaneDividerKind
        let layer: Int
        let isBridge: Bool
        let isTunnel: Bool
    }

    private struct RenderArrow {
        let mapPoint: MKMapPoint
        let headingRad: CGFloat
        let token: String
        let layer: Int
        let isBridge: Bool
    }

    private struct RenderCrosswalk {
        let mapPoint: MKMapPoint
        let angleRad: CGFloat
        let roadWidthM: CGFloat
        let isOneWay: Bool
        let isTrafficSignal: Bool
        let layer: Int
        let isBridge: Bool
    }

    private struct RenderStopBar {
        let startPoint: MKMapPoint
        let endPoint: MKMapPoint
        let layer: Int
        let isBridge: Bool
    }

    private struct RenderGoreChevron {
        let boundaryPoints: [MKMapPoint]
        let chevronStrokes: [[MKMapPoint]]
        let layer: Int
        let isBridge: Bool
    }

    private struct RenderMapSign {
        let mapPoint: MKMapPoint
        let kind: MapVnSignKind
        let priority: Int
        let layer: Int
        let isBridge: Bool
    }

    private struct RenderLabel {
        let mapPoint: MKMapPoint
        let text: String
        let tangentDeg: Double
        let layer: Int
        let isBridge: Bool
        let isMajor: Bool
    }

    private struct RenderGuidanceLane {
        let mapPoints: [MKMapPoint]
        let layer: Int
        let isBridge: Bool
    }

    private struct CompiledGeometry {
        let version: Int
        let isDarkMode: Bool
        let tileCanvasRects: [MKMapRect]
        let sortedLayerBuckets: [Int]
        let surfacesByLayer: [Int: [RenderSurface]]
        let dividersByLayer: [Int: [RenderDivider]]
        let arrowsByLayer: [Int: [RenderArrow]]
        let crosswalksByLayer: [Int: [RenderCrosswalk]]
        let stopBarsByLayer: [Int: [RenderStopBar]]
        let goreChevronsByLayer: [Int: [RenderGoreChevron]]
        let mapSignsByLayer: [Int: [RenderMapSign]]
        let labelsByLayer: [Int: [RenderLabel]]
        let guidanceLanesByLayer: [Int: [RenderGuidanceLane]]
    }

    private let compileLock = NSLock()
    private var cachedCompiled: CompiledGeometry?

    init(overlay: SuperMapHdOverlay) {
        self.hdOverlay = overlay
        super.init(overlay: overlay)
        _ = compiledGeometry(for: overlay.currentState())
    }

    private func compiledGeometry(for state: SuperMapHdOverlay.SnapshotState) -> CompiledGeometry {
        compileLock.lock()
        if let hit = cachedCompiled, hit.version == state.version {
            compileLock.unlock()
            return hit
        }
        compileLock.unlock()

        let built = Self.buildCompiledGeometry(from: state)
        compileLock.lock()
        if cachedCompiled == nil || (cachedCompiled?.version ?? 0) <= built.version {
            cachedCompiled = built
        }
        let result = cachedCompiled ?? built
        compileLock.unlock()
        return result
    }

    private static func buildCompiledGeometry(from state: SuperMapHdOverlay.SnapshotState) -> CompiledGeometry {
        var seenSurfaceIds = Set<Int64>()
        var seenArrowKeys = Set<String>()
        var seenCrosswalkIds = Set<Int64>()
        var seenStopBarKeys = Set<String>()
        var seenGoreIds = Set<String>()
        var seenSignIds = Set<String>()
        var seenLabelIds = Set<Int64>()
        var seenCenterlineKeys = Set<String>()

        var surfMap: [Int: [RenderSurface]] = [:]
        var divMap: [Int: [RenderDivider]] = [:]
        var arrMap: [Int: [RenderArrow]] = [:]
        var cwMap: [Int: [RenderCrosswalk]] = [:]
        var sbMap: [Int: [RenderStopBar]] = [:]
        var goreMap: [Int: [RenderGoreChevron]] = [:]
        var signMap: [Int: [RenderMapSign]] = [:]
        var lblMap: [Int: [RenderLabel]] = [:]
        var guideMap: [Int: [RenderGuidanceLane]] = [:]
        var allLayers = Set<Int>()

        // Purple `NavRoutePolyline` now handles full lane-by-lane guidance & S-curve lane changes cleanly without double-line overlap
        let shouldComputeGuidance = false && (state.navTurnDirection != 0)
            && ((state.navTurnDistanceMeters ?? 999) <= 200)
            && (state.userCoordinate != nil)

        var candidateCenterlines: [PrecomputedLaneCenterline] = []
        var tileCanvasRects: [MKMapRect] = []
        var seenCanvasTileKeys = Set<String>()

        for tile in state.tiles {
            if tile.isCompleteTile, seenCanvasTileKeys.insert(tile.tileKey).inserted {
                let parts = tile.tileKey.split(separator: "/")
                if parts.count == 3, let z = Int(parts[0]), let tx = Int(parts[1]), let ty = Int(parts[2]) {
                    let b = SlippyTileKey(z: z, x: tx, y: ty).boundingBox()
                    let nw = MKMapPoint(CLLocationCoordinate2D(latitude: b.north, longitude: b.west))
                    let se = MKMapPoint(CLLocationCoordinate2D(latitude: b.south, longitude: b.east))
                    let minX = min(nw.x, se.x)
                    let minY = min(nw.y, se.y)
                    let wRect = abs(se.x - nw.x)
                    let hRect = abs(se.y - nw.y)
                    // Slight 0.6 mapPoint overlap eliminates sub-pixel hairline seams between adjacent Z15 tiles
                    tileCanvasRects.append(MKMapRect(x: minX - 0.6, y: minY - 0.6, width: wRect + 1.2, height: hRect + 1.2))
                }
            }
            var tileAcceptedRoadIds = Set<Int64>()

            for s in tile.roadSurfaces where s.coordinates.count >= 2 {
                if !seenSurfaceIds.insert(s.roadId).inserted { continue }
                tileAcceptedRoadIds.insert(s.roadId)
                let grade = Self.effectiveGrade(layer: s.layer, isBridge: s.isBridge, isTunnel: s.isTunnel)
                allLayers.insert(grade)
                let mps = s.coordinates.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                let taperAsphalt = s.taperPolygonCoords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                let taperCasing = s.taperCasingQuadCoords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                surfMap[grade, default: []].append(RenderSurface(
                    mapPoints: mps,
                    taperAsphaltQuads: taperAsphalt,
                    taperCasingQuads: taperCasing,
                    widthM: CGFloat(max(3.2, s.widthM)),
                    startRoundCapRadiusM: CGFloat(max(0.0, s.startRoundCapRadiusM)),
                    endRoundCapRadiusM: CGFloat(max(0.0, s.endRoundCapRadiusM)),
                    isMajor: s.isMajor,
                    layer: grade,
                    isBridge: s.isBridge || grade > 0,
                    isTunnel: s.isTunnel || grade < 0,
                    flatStartCap: s.flatStartCap,
                    flatEndCap: s.flatEndCap
                ))
            }

            for d in tile.laneDividers where d.coordinates.count >= 2 {
                guard tileAcceptedRoadIds.contains(d.roadId) || d.kind == .intersectionGuideArc else { continue }
                let grade = Self.effectiveGrade(layer: d.layer, isBridge: d.isBridge, isTunnel: d.isTunnel)
                allLayers.insert(grade)
                let mps = d.coordinates.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                divMap[grade, default: []].append(RenderDivider(
                    mapPoints: mps,
                    kind: d.kind,
                    layer: grade,
                    isBridge: d.isBridge || grade > 0,
                    isTunnel: d.isTunnel || grade < 0
                ))
            }

            for a in tile.laneArrows {
                let aKey = "\(a.roadId)_\(a.laneIndex)_\(Int((a.coordinate.latitude * 10000).rounded()))"
                if !seenArrowKeys.insert(aKey).inserted { continue }
                let grade = Self.effectiveGrade(layer: a.layer, isBridge: a.isBridge, isTunnel: false)
                allLayers.insert(grade)
                arrMap[grade, default: []].append(RenderArrow(
                    mapPoint: MKMapPoint(CLLocationCoordinate2D(latitude: a.coordinate.latitude, longitude: a.coordinate.longitude)),
                    headingRad: CGFloat(a.headingDeg * .pi / 180.0),
                    token: a.token,
                    layer: grade,
                    isBridge: a.isBridge || grade > 0
                ))
            }

            for cw in tile.crosswalks {
                if !seenCrosswalkIds.insert(cw.id).inserted { continue }
                let grade = Self.effectiveGrade(layer: cw.layer, isBridge: cw.isBridge, isTunnel: false)
                allLayers.insert(grade)
                let screenAngleRad = CGFloat((cw.tangentDeg - 90.0) * .pi / 180.0)
                cwMap[grade, default: []].append(RenderCrosswalk(
                    mapPoint: MKMapPoint(CLLocationCoordinate2D(latitude: cw.coordinate.latitude, longitude: cw.coordinate.longitude)),
                    angleRad: screenAngleRad,
                    roadWidthM: CGFloat(max(3.2, cw.roadWidthM)),
                    isOneWay: cw.isOneWay,
                    isTrafficSignal: cw.isTrafficSignal,
                    layer: grade,
                    isBridge: cw.isBridge || grade > 0
                ))
            }

            for sb in tile.stopBars {
                let sbKey = "\(sb.roadId)_\(Int((sb.startCoord.latitude * 10000).rounded()))"
                if !seenStopBarKeys.insert(sbKey).inserted { continue }
                let grade = Self.effectiveGrade(layer: sb.layer, isBridge: sb.isBridge, isTunnel: false)
                allLayers.insert(grade)
                sbMap[grade, default: []].append(RenderStopBar(
                    startPoint: MKMapPoint(CLLocationCoordinate2D(latitude: sb.startCoord.latitude, longitude: sb.startCoord.longitude)),
                    endPoint: MKMapPoint(CLLocationCoordinate2D(latitude: sb.endCoord.latitude, longitude: sb.endCoord.longitude)),
                    layer: grade,
                    isBridge: sb.isBridge || grade > 0
                ))
            }

            for gc in tile.goreChevrons where gc.boundaryCoords.count >= 3 {
                if !seenGoreIds.insert(gc.id).inserted { continue }
                let grade = Self.effectiveGrade(layer: gc.layer, isBridge: gc.isBridge, isTunnel: false)
                allLayers.insert(grade)
                let bPts = gc.boundaryCoords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                let cStrokes = gc.chevronStrokes.map { stroke in
                    stroke.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                }
                goreMap[grade, default: []].append(RenderGoreChevron(
                    boundaryPoints: bPts,
                    chevronStrokes: cStrokes,
                    layer: grade,
                    isBridge: gc.isBridge || grade > 0
                ))
            }

            for ms in tile.mapSigns {
                if !seenSignIds.insert(ms.id).inserted { continue }
                let grade = Self.effectiveGrade(layer: ms.layer, isBridge: ms.isBridge, isTunnel: false)
                allLayers.insert(grade)
                signMap[grade, default: []].append(RenderMapSign(
                    mapPoint: MKMapPoint(CLLocationCoordinate2D(latitude: ms.coordinate.latitude, longitude: ms.coordinate.longitude)),
                    kind: ms.kind,
                    priority: ms.priority,
                    layer: grade,
                    isBridge: ms.isBridge || grade > 0
                ))
            }

            for lbl in tile.roadLabels {
                if !seenLabelIds.insert(lbl.roadId).inserted { continue }
                let grade = Self.effectiveGrade(layer: lbl.layer, isBridge: lbl.isBridge, isTunnel: false)
                allLayers.insert(grade)
                lblMap[grade, default: []].append(RenderLabel(
                    mapPoint: MKMapPoint(CLLocationCoordinate2D(latitude: lbl.coordinate.latitude, longitude: lbl.coordinate.longitude)),
                    text: lbl.text,
                    tangentDeg: lbl.tangentDeg,
                    layer: grade,
                    isBridge: lbl.isBridge || grade > 0,
                    isMajor: lbl.isMajor
                ))
            }

            if shouldComputeGuidance {
                for cl in tile.laneCenterlines where cl.coordinates.count >= 2 && !cl.isTunnel {
                    let clKey = "\(cl.roadId)_\(cl.laneIndex)"
                    if seenCenterlineKeys.insert(clKey).inserted {
                        candidateCenterlines.append(cl)
                    }
                }
            }
        }

        if shouldComputeGuidance, let userCoord = state.userCoordinate {
            let matching = Self.selectGuidanceCenterlines(
                from: candidateCenterlines,
                userCoord: userCoord,
                userCourseDeg: state.userCourseDeg,
                turnDirection: state.navTurnDirection
            )
            for cl in matching {
                let grade = Self.effectiveGrade(layer: cl.layer, isBridge: cl.isBridge, isTunnel: cl.isTunnel)
                allLayers.insert(grade)
                let mps = cl.coordinates.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                guideMap[grade, default: []].append(RenderGuidanceLane(
                    mapPoints: mps,
                    layer: grade,
                    isBridge: cl.isBridge || grade > 0
                ))
            }
        }

        return CompiledGeometry(
            version: state.version,
            isDarkMode: state.isDarkMode,
            tileCanvasRects: tileCanvasRects,
            sortedLayerBuckets: allLayers.sorted(),
            surfacesByLayer: surfMap,
            dividersByLayer: divMap,
            arrowsByLayer: arrMap,
            crosswalksByLayer: cwMap,
            stopBarsByLayer: sbMap,
            goreChevronsByLayer: goreMap,
            mapSignsByLayer: signMap,
            labelsByLayer: lblMap,
            guidanceLanesByLayer: guideMap
        )
    }

    private static func effectiveGrade(layer: Int, isBridge: Bool, isTunnel: Bool) -> Int {
        if isTunnel { return min(-1, layer) }
        if isBridge { return max(1, layer) }
        return layer
    }

    private static func selectGuidanceCenterlines(
        from centerlines: [PrecomputedLaneCenterline],
        userCoord: CLLocationCoordinate2D,
        userCourseDeg: Double,
        turnDirection: Int
    ) -> [PrecomputedLaneCenterline] {
        let cosLat = max(0.2, cos(userCoord.latitude * .pi / 180.0))
        var scored: [(PrecomputedLaneCenterline, Double)] = []

        for cl in centerlines {
            let matchesTurn: Bool
            if turnDirection < 0 {
                matchesTurn = cl.turnPermissions.contains { $0.contains("left") || $0 == "reverse" }
            } else if turnDirection > 0 {
                matchesTurn = cl.turnPermissions.contains { $0.contains("right") }
            } else {
                matchesTurn = cl.turnPermissions.contains { $0 == "through" || $0 == "none" }
            }
            guard matchesTurn else { continue }

            var hDiff = abs(cl.bearingDeg - userCourseDeg).truncatingRemainder(dividingBy: 360.0)
            if hDiff > 180.0 { hDiff = 360.0 - hDiff }
            guard hDiff <= 52.0 else { continue }

            var minDistM = Double.greatestFiniteMagnitude
            for c in cl.coordinates {
                let dx = (c.longitude - userCoord.longitude) * 111320.0 * cosLat
                let dy = (c.latitude - userCoord.latitude) * 111320.0
                let d = hypot(dx, dy)
                if d < minDistM { minDistM = d }
            }
            if minDistM <= 150.0 {
                scored.append((cl, minDistM))
            }
        }
        return scored.sorted { $0.1 < $1.1 }.prefix(2).map { $0.0 }
    }

    // MARK: - 60 FPS CoreGraphics / CoreText Draw Pass (Multi-Zoom Z11.2 -> Z20, Zero Flicker)
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        ctx.interpolationQuality = .low
        let geom = compiledGeometry(for: hdOverlay.currentState())
        guard !geom.sortedLayerBuckets.isEmpty else { return }

        // Permanent Zoom-Locked GOFA+ SuperMap HD (Z11.5 -> Z20): NEVER disappears or pops on zoom in/out!
        let zoomLevel = log2(max(1e-9, Double(zoomScale) * MKMapSize.world.width / 256.0))
        guard zoomLevel >= 11.5 else { return }

        // Compute exact local scale right at the tile midpoint (accurate across any latitude with MKMapRect.world!)
        let midCoord = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate
        let clampedLat = max(-75.0, min(75.0, midCoord.latitude))
        let refCoord = CLLocationCoordinate2D(latitude: clampedLat, longitude: midCoord.longitude)
        let mpA = MKMapPoint(refCoord)
        let mpB = MKMapPoint(CLLocationCoordinate2D(latitude: clampedLat + 0.0001, longitude: midCoord.longitude))
        let ptA = point(for: mpA)
        let ptB = point(for: mpB)
        let ptsPerMeter = CGFloat(hypot(ptB.x - ptA.x, ptB.y - ptA.y) / 11.132)
        guard ptsPerMeter > 0.0001 else { return }

        let isDark = geom.isDarkMode
        let invZoom: CGFloat = 1.0 / max(1e-6, CGFloat(zoomScale))
        // Continuous LOD down to Z12.4 so 3D 60°-pitched horizon tiles NEVER pop or disappear!
        let showLocalStreets = (zoomLevel >= 12.6)
        let showDetailedLanes = (zoomLevel >= 12.4)
        let showCrosswalks = (zoomLevel >= 16.0)
        let showArrows = (zoomLevel >= 15.6)
        let detailAlpha: CGFloat = CGFloat(min(1.0, max(0.0, (zoomLevel - 12.3) / 0.9)))
        let surfaceAlpha: CGFloat = 1.0

        // Standalone Unified Independent Map Palette:
        // - Cohesive matte background canvas hides 100% of Apple Maps' misaligned base roads
        // - Soft Light-Gray lane surface (`nền làn đường màu xám sáng sáng nhẹ`)
        // - Subtle, tidy muted lane lines (`vạch kẻ đường làm mờ mờ thôi nhìn cho gọn`)
        let standaloneCanvasColor = isDark
            ? UIColor(red: 30/255, green: 34/255, blue: 42/255, alpha: 0.95).cgColor
            : UIColor(red: 237/255, green: 240/255, blue: 245/255, alpha: 0.96).cgColor
        let landMaskColor = isDark
            ? UIColor(red: 30/255, green: 34/255, blue: 42/255, alpha: surfaceAlpha).cgColor
            : UIColor(red: 237/255, green: 240/255, blue: 245/255, alpha: surfaceAlpha).cgColor

        let asphaltColor = isDark
            ? UIColor(red: 118/255, green: 124/255, blue: 135/255, alpha: surfaceAlpha).cgColor
            : UIColor(red: 176/255, green: 183/255, blue: 194/255, alpha: surfaceAlpha).cgColor
        let outerCurbWhite = isDark
            ? UIColor(red: 168/255, green: 176/255, blue: 190/255, alpha: 0.34 * surfaceAlpha).cgColor
            : UIColor(red: 136/255, green: 145/255, blue: 160/255, alpha: 0.42 * surfaceAlpha).cgColor
        let bridgeShadowColor = UIColor(red: 8/255, green: 12/255, blue: 22/255, alpha: (isDark ? 0.42 : 0.22) * surfaceAlpha).cgColor
        _ = bridgeShadowColor
        let dashedWhite = isDark
            ? UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 0.34 * detailAlpha).cgColor
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.50 * detailAlpha).cgColor
        let centerYellow = isDark
            ? UIColor(red: 242/255, green: 204/255, blue: 108/255, alpha: 0.48 * detailAlpha).cgColor
            : UIColor(red: 234/255, green: 186/255, blue: 72/255, alpha: 0.58 * detailAlpha).cgColor
        let guideArcWhite = UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.26 * detailAlpha).cgColor
        let tunnelAsphalt = UIColor(red: 112/255, green: 118/255, blue: 158/255, alpha: 0.38 * surfaceAlpha).cgColor
        let tunnelDash = UIColor(red: 165/255, green: 140/255, blue: 248/255, alpha: 0.46 * surfaceAlpha).cgColor

        let visibleRect = mapRect.insetBy(dx: -mapRect.width * 0.25, dy: -mapRect.height * 0.25)

        func intersectsTile(_ mps: [MKMapPoint]) -> Bool {
            for mp in mps {
                if visibleRect.contains(mp) { return true }
            }
            if mps.count >= 2 {
                var r = MKMapRect(x: mps[0].x, y: mps[0].y, width: 0, height: 0)
                for i in 1..<mps.count {
                    r = r.union(MKMapRect(x: mps[i].x, y: mps[i].y, width: 0, height: 0))
                }
                return r.intersects(visibleRect)
            }
            return false
        }

        func toCG(_ mps: [MKMapPoint]) -> [CGPoint] {
            mps.map { point(for: $0) }
        }

        // STAGE 00: Standalone Independent Map Land Canvas across all loaded Z15 tiles!
        // Guarantees 100% uniform standalone map look — Apple Maps' differently-sized/shifted base roads NEVER peek out!
        if zoomLevel >= 12.2 {
            if !geom.tileCanvasRects.isEmpty {
                ctx.saveGState()
                ctx.setFillColor(standaloneCanvasColor)
                for tRect in geom.tileCanvasRects where tRect.intersects(visibleRect) {
                    let cgRect = rect(for: tRect)
                    ctx.fill(cgRect)
                }
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.setStrokeColor(landMaskColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for grade in geom.sortedLayerBuckets where grade >= 0 {
                guard let surfaces = geom.surfacesByLayer[grade] else { continue }
                for surf in surfaces where (showLocalStreets || surf.isMajor) && intersectsTile(surf.mapPoints) {
                    let pts = toCG(surf.mapPoints)
                    guard pts.count >= 2 else { continue }
                    let maskExtraM: CGFloat = (surf.isMajor || grade > 0) ? 16.0 : 10.0
                    ctx.setLineWidth(max(2.2 * invZoom, (surf.widthM + maskExtraM) * ptsPerMeter))
                    strokePolyline(pts, in: ctx)
                }
            }
            ctx.restoreGState()
        }

        // Strict Bottom-to-Top Z-Index by OSM `layer` / `bridge=yes`
        for grade in geom.sortedLayerBuckets {
            if let surfaces = geom.surfacesByLayer[grade], !surfaces.isEmpty {
                let activeSurfaces = surfaces.filter { (showLocalStreets || $0.isMajor) && intersectsTile($0.mapPoints) }

                // 3D Elevated Overpass / Flyover Structure (cast elevation shadow + raised concrete side parapets!)
                if grade > 0 && !activeSurfaces.isEmpty {
                    let elevShiftX = max(2.2 * invZoom, 2.2 * ptsPerMeter)
                    let elevShiftY = max(2.8 * invZoom, 2.8 * ptsPerMeter)
                    // 1. Offset 3D Elevation Drop Shadow on the lower intersection
                    ctx.saveGState()
                    ctx.translateBy(x: elevShiftX, y: elevShiftY)
                    ctx.setStrokeColor(UIColor(red: 4/255, green: 7/255, blue: 15/255, alpha: isDark ? 0.62 : 0.34).cgColor)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.butt)
                    for surf in activeSurfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.setLineWidth(max(2.0 * invZoom, (surf.widthM + 2.2) * ptsPerMeter))
                        strokePolyline(pts, in: ctx)
                    }
                    ctx.restoreGState()

                    // 2. 3D Extruded Concrete Bridge Deck Parapet Walls (outer structural rim)
                    ctx.saveGState()
                    ctx.setStrokeColor(isDark
                        ? UIColor(red: 148/255, green: 163/255, blue: 184/255, alpha: 0.92).cgColor
                        : UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.96).cgColor)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.butt)
                    for surf in activeSurfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.setLineWidth(max(1.8 * invZoom, (surf.widthM + 1.45) * ptsPerMeter))
                        strokePolyline(pts, in: ctx)
                    }
                    ctx.restoreGState()
                }

                // 3D Underpass / Tunnel Retaining Walls & Concrete Portal Caps (`grade < 0`)
                if grade < 0 && !activeSurfaces.isEmpty {
                    ctx.saveGState()
                    ctx.setStrokeColor(UIColor(red: 79/255, green: 70/255, blue: 229/255, alpha: 0.42).cgColor)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.butt)
                    for surf in activeSurfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.setLineWidth(max(1.8 * invZoom, (surf.widthM + 1.3) * ptsPerMeter))
                        strokePolyline(pts, in: ctx)

                        // Draw crisp 3D Concrete Tunnel Portal Caps at entrance & exit mouths
                        if pts.count >= 2 && zoomLevel >= 14.2 {
                            let portalThick = max(2.2 * invZoom, 1.35 * ptsPerMeter)
                            let portalHalfW = (surf.widthM * 0.56) * ptsPerMeter
                            let ends: [(CGPoint, CGPoint)] = [(pts[0], pts[1]), (pts[pts.count - 1], pts[pts.count - 2])]
                            for (pEnd, pAdj) in ends {
                                let ang = atan2(pAdj.y - pEnd.y, pAdj.x - pEnd.x)
                                let nx = -sin(ang), ny = cos(ang)
                                ctx.saveGState()
                                ctx.setStrokeColor(UIColor(red: 199/255, green: 210/255, blue: 254/255, alpha: 0.90).cgColor)
                                ctx.setLineWidth(portalThick)
                                ctx.setLineCap(.round)
                                ctx.beginPath()
                                ctx.move(to: CGPoint(x: pEnd.x - nx * portalHalfW, y: pEnd.y - ny * portalHalfW))
                                ctx.addLine(to: CGPoint(x: pEnd.x + nx * portalHalfW, y: pEnd.y + ny * portalHalfW))
                                ctx.strokePath()
                                ctx.restoreGState()
                            }
                        }
                    }
                    ctx.restoreGState()
                }

                // STAGE 1: Unified Outer White Curb Casing Pass (Explicit per-end join disks -> ZERO white U-shaped rings across roads!)
                if grade == 0 && !activeSurfaces.isEmpty {
                    ctx.saveGState()
                    ctx.setStrokeColor(outerCurbWhite)
                    ctx.setFillColor(outerCurbWhite)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.butt)
                    let curbMarginM = CGFloat(LaneTileCacheManager.outerCurbMarginM)
                    let curbTotalAddM = curbMarginM * 2.0
                    for surf in activeSurfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        if !surf.taperCasingQuads.isEmpty {
                            fillQuadStrip(toCG(surf.taperCasingQuads), in: ctx)
                        } else {
                            ctx.setLineWidth(max(1.5 * invZoom, (surf.widthM + curbTotalAddM) * ptsPerMeter))
                            strokePolyline(pts, in: ctx)
                        }
                        if surf.startRoundCapRadiusM > 0.05, let p0 = pts.first {
                            let r = (surf.startRoundCapRadiusM + curbMarginM) * ptsPerMeter
                            ctx.fillEllipse(in: CGRect(x: p0.x - r, y: p0.y - r, width: r * 2, height: r * 2))
                        }
                        if surf.endRoundCapRadiusM > 0.05, let pN = pts.last {
                            let r = (surf.endRoundCapRadiusM + curbMarginM) * ptsPerMeter
                            ctx.fillEllipse(in: CGRect(x: pN.x - r, y: pN.y - r, width: r * 2, height: r * 2))
                        }
                    }
                    ctx.restoreGState()
                }

                // STAGE 2: Unified Monolithic High-Contrast Road Asphalt Surface
                // Drawn ON TOP OF Stage 1 across all roads in this grade, eliminating ALL pill rings, steps & V-notches!
                if !activeSurfaces.isEmpty {
                    ctx.saveGState()
                    let fillCol = (grade < 0) ? tunnelAsphalt : asphaltColor
                    ctx.setStrokeColor(fillCol)
                    ctx.setFillColor(fillCol)
                    ctx.setLineJoin(.round)
                    ctx.setLineCap(.butt)

                    for surf in activeSurfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        if !surf.taperAsphaltQuads.isEmpty {
                            fillQuadStrip(toCG(surf.taperAsphaltQuads), in: ctx)
                        } else {
                            ctx.setLineWidth(max(1.2 * invZoom, surf.widthM * ptsPerMeter))
                            strokePolyline(pts, in: ctx)
                        }
                        if grade == 0 && surf.startRoundCapRadiusM > 0.05, let p0 = pts.first {
                            let r = surf.startRoundCapRadiusM * ptsPerMeter
                            ctx.fillEllipse(in: CGRect(x: p0.x - r, y: p0.y - r, width: r * 2, height: r * 2))
                        }
                        if grade == 0 && surf.endRoundCapRadiusM > 0.05, let pN = pts.last {
                            let r = surf.endRoundCapRadiusM * ptsPerMeter
                            ctx.fillEllipse(in: CGRect(x: pN.x - r, y: pN.y - r, width: r * 2, height: r * 2))
                        }
                    }
                    ctx.restoreGState()
                }
            }

            // STAGE 3: RAZOR-SHARP LANE DIVIDERS, SOLID CHANNELIZATION LINES & INTERSECTION GUIDE ARCS
            if let dividers = geom.dividersByLayer[grade], !dividers.isEmpty {
                for div in dividers where intersectsTile(div.mapPoints) {
                    if div.kind == .tunnelCenterDashed {
                        let pts = toCG(div.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.saveGState()
                        ctx.setStrokeColor(tunnelDash)
                        ctx.setLineCap(.butt)
                        ctx.setLineJoin(.round)
                        ctx.setLineWidth(max(1.1 * invZoom, 0.38 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [max(2.0 * invZoom, 3.8 * ptsPerMeter), max(1.8 * invZoom, 3.2 * ptsPerMeter)])
                        strokePolyline(pts, in: ctx)
                        ctx.restoreGState()
                        continue
                    }

                    guard showDetailedLanes || div.kind == .edgeSolidWhite else { continue }
                    if div.kind == .intersectionGuideArc && !showCrosswalks { continue }
                    let pts = toCG(div.mapPoints)
                    guard pts.count >= 2 else { continue }

                    ctx.saveGState()
                    ctx.setLineCap(.butt)
                    ctx.setLineJoin(.round)
                    switch div.kind {
                    case .edgeSolidWhite:
                        ctx.setStrokeColor(outerCurbWhite)
                        ctx.setLineWidth(max(0.75 * invZoom, 0.18 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [])
                    case .centerDoubleYellow:
                        ctx.setStrokeColor(centerYellow)
                        ctx.setLineWidth(max(0.75 * invZoom, 0.16 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [])
                    case .dashedYellow:
                        ctx.setStrokeColor(centerYellow)
                        ctx.setLineWidth(max(0.78 * invZoom, 0.18 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [max(1.9 * invZoom, 2.8 * ptsPerMeter), max(2.2 * invZoom, 3.6 * ptsPerMeter)])
                    case .dashedWhite:
                        ctx.setStrokeColor(dashedWhite)
                        ctx.setLineWidth(max(0.75 * invZoom, 0.18 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [max(1.8 * invZoom, 2.6 * ptsPerMeter), max(2.2 * invZoom, 3.8 * ptsPerMeter)])
                    case .solidWhite:
                        ctx.setStrokeColor(dashedWhite)
                        ctx.setLineWidth(max(0.85 * invZoom, 0.20 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [])
                    case .intersectionGuideArc:
                        ctx.setStrokeColor(guideArcWhite)
                        ctx.setLineWidth(max(0.70 * invZoom, 0.16 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [max(1.6 * invZoom, 1.8 * ptsPerMeter), max(1.8 * invZoom, 2.2 * ptsPerMeter)])
                    case .tunnelCenterDashed:
                        break
                    }
                    strokePolyline(pts, in: ctx)
                    ctx.restoreGState()
                }
            }

            // STAGE 3B: QCVN 4.1 Y-BIFURCATION GORE CHEVRON ISLANDS & QCVN 7.1 MAJOR INTERSECTION STOP BARS
            if showCrosswalks, let gores = geom.goreChevronsByLayer[grade], !gores.isEmpty {
                ctx.saveGState()
                ctx.setStrokeColor(dashedWhite)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                for gore in gores where intersectsTile(gore.boundaryPoints) {
                    let bPts = toCG(gore.boundaryPoints)
                    if bPts.count >= 3 {
                        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.35 * detailAlpha).cgColor)
                        ctx.beginPath()
                        ctx.move(to: bPts[0])
                        for i in 1..<bPts.count { ctx.addLine(to: bPts[i]) }
                        ctx.closePath()
                        ctx.fillPath()

                        ctx.setLineWidth(max(1.05 * invZoom, 0.24 * ptsPerMeter))
                        strokePolyline(bPts, in: ctx)
                    }
                    ctx.setLineWidth(max(0.95 * invZoom, 0.22 * ptsPerMeter))
                    for ch in gore.chevronStrokes {
                        let cPts = toCG(ch)
                        if cPts.count >= 3 {
                            strokePolyline(cPts, in: ctx)
                        }
                    }
                }
                ctx.restoreGState()
            }

            if showCrosswalks, let sbs = geom.stopBarsByLayer[grade], !sbs.isEmpty {
                ctx.saveGState()
                ctx.setStrokeColor(dashedWhite)
                ctx.setLineCap(.butt)
                ctx.setLineWidth(max(1.1 * invZoom, 0.36 * ptsPerMeter))
                for sb in sbs where visibleRect.contains(sb.startPoint) || visibleRect.contains(sb.endPoint) {
                    let a = point(for: sb.startPoint)
                    let b = point(for: sb.endPoint)
                    ctx.beginPath()
                    ctx.move(to: a)
                    ctx.addLine(to: b)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }

            // STAGE 4: DECLUTTERED SUBTLE ZEBRA CROSSWALKS (marked crossings ONLY!) & 3D STANDING TRAFFIC LIGHT POLES
            if showCrosswalks, let crosswalks = geom.crosswalksByLayer[grade], !crosswalks.isEmpty {
                let zebraColor = isDark
                    ? UIColor(red: 248/255, green: 250/255, blue: 252/255, alpha: 0.34 * detailAlpha).cgColor
                    : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.48 * detailAlpha).cgColor
                for cw in crosswalks where visibleRect.contains(cw.mapPoint) {
                    let p = point(for: cw.mapPoint)
                    ctx.saveGState()
                    ctx.translateBy(x: p.x, y: p.y)
                    ctx.rotate(by: cw.angleRad)

                    let patchW = max(2.0, (cw.roadWidthM - 0.8) * ptsPerMeter)
                    // ONLY paint zebra stripes for genuine marked pedestrian crossings (`!cw.isTrafficSignal`)!
                    if !cw.isTrafficSignal {
                        let usableW = max(1.6, (cw.roadWidthM - 1.2) * ptsPerMeter)
                        let barLen = 2.5 * ptsPerMeter
                        let barW = max(0.75 * invZoom, 0.38 * ptsPerMeter)
                        let step = 0.90 * ptsPerMeter
                        let barCount = max(3, Int((usableW / max(0.5, step)).rounded()))
                        let actualSpan = CGFloat(barCount - 1) * step
                        ctx.setFillColor(zebraColor)
                        for i in 0..<barCount {
                            let yOff = -actualSpan * 0.5 + CGFloat(i) * step
                            ctx.fill(CGRect(x: -barLen * 0.5, y: yOff - barW * 0.5, width: barLen, height: barW))
                        }
                    } else {
                        // Signalized node: subtle stop line only (no fake zebra crosswalk spam!)
                        ctx.setFillColor(zebraColor)
                        let stopThick = max(1.0 * invZoom, 0.36 * ptsPerMeter)
                        if cw.isOneWay {
                            ctx.fill(CGRect(x: -stopThick * 0.5, y: -patchW * 0.46, width: stopThick, height: patchW * 0.92))
                        } else {
                            ctx.fill(CGRect(x: -stopThick * 0.5, y: 0.08 * ptsPerMeter, width: stopThick, height: patchW * 0.44))
                        }
                    }
                    ctx.restoreGState()

                    if cw.isTrafficSignal && zoomLevel >= 16.3 {
                        let tx = cos(cw.angleRad)
                        let ty = sin(cw.angleRad)
                        let rx = -ty
                        let ry = tx
                        let poleX = p.x - tx * (2.4 * ptsPerMeter) + rx * ((cw.roadWidthM * 0.5 + 1.6) * ptsPerMeter)
                        let poleY = p.y - ty * (2.4 * ptsPerMeter) + ry * ((cw.roadWidthM * 0.5 + 1.6) * ptsPerMeter)
                        let armDir: CGFloat = (rx < 0) ? 1.0 : -1.0
                        draw3DStandingMapTrafficLight(
                            ctx: ctx,
                            at: CGPoint(x: poleX, y: poleY),
                            invZoom: invZoom,
                            ppm: ptsPerMeter,
                            armDir: armDir,
                            alpha: detailAlpha
                        )
                    }
                }
            }

            // STAGE 5: MUTED, COMPACT IN-LANE DIRECTION ARROWS (Strictly scaled inside 3.20m lane — NEVER overlaps lane dividers!)
            if showArrows && ptsPerMeter >= 1.05 * invZoom, let arrows = geom.arrowsByLayer[grade], !arrows.isEmpty {
                let arrowAlpha: CGFloat = (isDark ? 0.34 : 0.48) * detailAlpha
                for arrow in arrows where visibleRect.contains(arrow.mapPoint) {
                    let p = point(for: arrow.mapPoint)
                    ctx.saveGState()
                    ctx.translateBy(x: p.x, y: p.y)
                    ctx.rotate(by: arrow.headingRad)
                    drawPaintedLaneArrow(ctx: ctx, token: arrow.token, ppm: ptsPerMeter, invZoom: invZoom, alpha: arrowAlpha)
                    ctx.restoreGState()
                }
            }

            // STAGE 6: GLOWING CYAN GUIDANCE PATH (< 200m to maneuver, steers into matching turn lane)
            if let guideLanes = geom.guidanceLanesByLayer[grade], !guideLanes.isEmpty {
                for gl in guideLanes where intersectsTile(gl.mapPoints) {
                    let pts = toCG(gl.mapPoints)
                    guard pts.count >= 2 else { continue }
                    drawGlowingGuidancePath(pts: pts, ppm: ptsPerMeter, in: ctx)
                }
            }

            // STAGE 7: CLEAN GOFA-STYLE ROAD NAME LABELS (Strict Zoom Gate + Screen-Space Collision Culling)
            if zoomLevel >= 15.5, let labels = geom.labelsByLayer[grade], !labels.isEmpty {
                var placedLabels: [CGPoint] = []
                let minLabelDistSq = pow(115.0 * invZoom, 2)
                let sortedLabels = labels.sorted { ($0.isMajor ? 1 : 0) > ($1.isMajor ? 1 : 0) }
                for lbl in sortedLabels where visibleRect.contains(lbl.mapPoint) {
                    if zoomLevel < 16.4 && !lbl.isMajor { continue }
                    let p = point(for: lbl.mapPoint)
                    var collides = false
                    for prev in placedLabels {
                        let dx = p.x - prev.x
                        let dy = p.y - prev.y
                        if (dx * dx + dy * dy) < minLabelDistSq { collides = true; break }
                    }
                    if collides { continue }
                    placedLabels.append(p)
                    drawRoadLabelWithHalo(
                        text: lbl.text,
                        at: p,
                        tangentDeg: lbl.tangentDeg,
                        invZoom: invZoom,
                        isDark: isDark,
                        isMajor: lbl.isMajor,
                        in: ctx
                    )
                }
            }

            // STAGE 8: DECLUTTERED ESSENTIAL QCVN 41:2019 SIGNS (Speed Limits, Cameras & Prohibitions ONLY — Zero Alley Triangle Spam!)
            if zoomLevel >= 16.2, let signs = geom.mapSignsByLayer[grade], !signs.isEmpty {
                var placedSigns: [CGPoint] = []
                let minSignDistSq = pow(68.0 * invZoom, 2)
                let essentialSigns = signs.filter { ms in
                    switch ms.kind {
                    case .speedLimit, .speedCamera, .redLightCamera, .noEntry, .noLeftTurn, .noRightTurn, .noUTurn:
                        return true
                    default:
                        return false
                    }
                }.sorted { $0.priority > $1.priority }

                for ms in essentialSigns where visibleRect.contains(ms.mapPoint) {
                    let p = point(for: ms.mapPoint)
                    var collides = false
                    for prev in placedSigns {
                        let dx = p.x - prev.x
                        let dy = p.y - prev.y
                        if (dx * dx + dy * dy) < minSignDistSq { collides = true; break }
                    }
                    if collides { continue }
                    placedSigns.append(p)
                    let isPeak = TimeAwareQcvnFilter.isPeakRestrictionHour()
                    let isTurnBan: Bool
                    switch ms.kind {
                    case .noLeftTurn, .noRightTurn, .noUTurn: isTurnBan = true
                    default: isTurnBan = false
                    }
                    ctx.saveGState()
                    if isTurnBan && !isPeak { ctx.setAlpha(0.58) }
                    drawMapVietnameseSignPost(
                        ctx: ctx,
                        at: p,
                        kind: ms.kind,
                        invZoom: invZoom,
                        isDark: isDark
                    )
                    ctx.restoreGState()
                }
            }
        }
    }

    private func fillQuadStrip(_ quadPts: [CGPoint], in ctx: CGContext) {
        guard quadPts.count >= 4 else { return }
        let quadCount = quadPts.count / 4
        ctx.beginPath()
        for q in 0..<quadCount {
            let base = q * 4
            ctx.move(to: quadPts[base])
            ctx.addLine(to: quadPts[base + 1])
            ctx.addLine(to: quadPts[base + 2])
            ctx.addLine(to: quadPts[base + 3])
            ctx.closePath()
        }
        ctx.fillPath()
    }

    // MARK: - Glowing Cyan Guidance Path (`#00E5FF` multi-pass ribbon)
    private func drawGlowingGuidancePath(pts: [CGPoint], ppm: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)

        ctx.setStrokeColor(UIColor(red: 0/255, green: 229/255, blue: 255/255, alpha: 0.24).cgColor)
        ctx.setLineWidth(max(4.0, 2.75 * ppm))
        strokePolyline(pts, in: ctx)

        ctx.setStrokeColor(UIColor(red: 0/255, green: 229/255, blue: 255/255, alpha: 0.50).cgColor)
        ctx.setLineWidth(max(2.4, 1.55 * ppm))
        strokePolyline(pts, in: ctx)

        ctx.setStrokeColor(UIColor(red: 186/255, green: 252/255, blue: 255/255, alpha: 0.94).cgColor)
        ctx.setLineWidth(max(1.2, 0.55 * ppm))
        ctx.setLineDash(phase: 0, lengths: [4.2 * ppm, 2.8 * ppm])
        strokePolyline(pts, in: ctx)

        ctx.restoreGState()
    }

    // MARK: - Thread-Safe CoreText Road Label with `textHaloWidth = 2.0` (`#1C2029`)
    private func drawRoadLabelWithHalo(
        text: String,
        at pt: CGPoint,
        tangentDeg: Double,
        invZoom: CGFloat,
        isDark: Bool,
        isMajor: Bool,
        in ctx: CGContext
    ) {
        let screenFontSize: CGFloat = isMajor ? 11.5 : 10.0
        let fontSize = screenFontSize * invZoom
        let textHaloWidth: CGFloat = 2.0
        let ctFont = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, [])

        var angleRad = CGFloat((tangentDeg - 90.0) * .pi / 180.0)
        while angleRad > .pi { angleRad -= 2.0 * .pi }
        while angleRad < -.pi { angleRad += 2.0 * .pi }
        if angleRad > .pi * 0.5 {
            angleRad -= .pi
        } else if angleRad < -.pi * 0.5 {
            angleRad += .pi
        }

        let haloColor = isDark
            ? UIColor(red: 28/255, green: 32/255, blue: 41/255, alpha: 0.96).cgColor // #1C2029
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.96).cgColor
        let fillColor = isDark
            ? UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 0.98).cgColor
            : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.96).cgColor

        ctx.saveGState()
        ctx.translateBy(x: pt.x, y: pt.y)
        ctx.rotate(by: angleRad)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.textMatrix = .identity

        let drawOrigin = CGPoint(x: -bounds.width * 0.5, y: -bounds.height * 0.30)

        ctx.setTextDrawingMode(.stroke)
        ctx.setLineJoin(.round)
        ctx.setLineWidth((textHaloWidth * 2.0) * invZoom)
        ctx.setStrokeColor(haloColor)
        ctx.textPosition = drawOrigin
        CTLineDraw(line, ctx)

        ctx.setTextDrawingMode(.fill)
        ctx.setFillColor(fillColor)
        ctx.textPosition = drawOrigin
        CTLineDraw(line, ctx)

        ctx.restoreGState()
    }

    /// Draws compact, soft muted in-lane direction arrows strictly scaled in real-world meters (`ppm`).
    /// Maximum lateral span is `1.04m` (`±0.52m`) inside a `3.20m` lane -> 100% guaranteed NEVER to overlap either lane boundary!
    private func drawPaintedLaneArrow(ctx: CGContext, token: String, ppm: CGFloat, invZoom: CGFloat = 1.0, alpha: CGFloat) {
        _ = invZoom
        guard ppm > 0.05 && alpha > 0.02 else { return }
        let parts = Set(token.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces).lowercased() })
        let hasThrough = parts.isEmpty || parts.contains("through") || parts.contains("none")
        let hasLeft = parts.contains("left") || parts.contains("slight_left") || parts.contains("sharp_left")
        let hasRight = parts.contains("right") || parts.contains("slight_right") || parts.contains("sharp_right")
        let hasReverse = parts.contains("reverse")

        let paint = UIColor(white: 1.0, alpha: alpha).cgColor
        let s = ppm // Strict metric scaling: 1.0 unit = 1.0 real meter inside the 3.20m lane!

        ctx.saveGState()
        ctx.setFillColor(paint)

        // Build ONE unified single-contour path so compound arrows NEVER double-blend at joints!
        let path = CGMutablePath()
        func poly(_ pts: [(CGFloat, CGFloat)]) {
            guard let f = pts.first else { return }
            path.move(to: CGPoint(x: f.0 * s, y: f.1 * s))
            for p in pts.dropFirst() {
                path.addLine(to: CGPoint(x: p.0 * s, y: p.1 * s))
            }
            path.closeSubpath()
        }

        let goStraight = hasThrough || (!hasLeft && !hasRight && !hasReverse)
        if goStraight && !hasLeft && !hasRight {
            // Pure Straight Arrow (total width = 0.64m inside 3.20m lane)
            poly([
                (0.0, -1.85),
                (0.32, -0.95),
                (0.11, -0.95),
                (0.11, 1.65),
                (-0.11, 1.65),
                (-0.11, -0.95),
                (-0.32, -0.95)
            ])
        } else if !goStraight && hasLeft && !hasRight {
            // Pure Left Turn Arrow (max span = [-0.52m .. +0.16m], strictly centered inside lane)
            poly([
                (0.04, 1.65),
                (0.24, 1.65),
                (0.24, -0.36),
                (-0.22, -0.82),
                (-0.22, -1.12),
                (-0.52, -0.70),
                (-0.22, -0.28),
                (-0.22, -0.56),
                (0.04, -0.30)
            ])
        } else if !goStraight && hasRight && !hasLeft {
            // Pure Right Turn Arrow (max span = [-0.24m .. +0.52m], strictly centered inside lane)
            poly([
                (-0.04, 1.65),
                (-0.24, 1.65),
                (-0.24, -0.36),
                (0.22, -0.82),
                (0.22, -1.12),
                (0.52, -0.70),
                (0.22, -0.28),
                (0.22, -0.56),
                (-0.04, -0.30)
            ])
        } else if goStraight && hasLeft && !hasRight {
            // Compound Through + Left Arrow (single contour, max width = [-0.52m .. +0.30m] = 0.82m << 3.20m lane!)
            poly([
                (0.04, -1.85),
                (0.32, -1.00),
                (0.14, -1.00),
                (0.14, 1.65),
                (-0.08, 1.65),
                (-0.08, 0.14),
                (-0.26, -0.06),
                (-0.26, 0.20),
                (-0.52, -0.18),
                (-0.26, -0.56),
                (-0.26, -0.32),
                (-0.08, -0.12),
                (-0.08, -1.00),
                (-0.24, -1.00)
            ])
        } else if goStraight && hasRight && !hasLeft {
            // Compound Through + Right Arrow (single contour, max width = [-0.30m .. +0.52m] = 0.82m << 3.20m lane!)
            poly([
                (-0.04, -1.85),
                (-0.32, -1.00),
                (-0.14, -1.00),
                (-0.14, 1.65),
                (0.08, 1.65),
                (0.08, 0.14),
                (0.26, -0.06),
                (0.26, 0.20),
                (0.52, -0.18),
                (0.26, -0.56),
                (0.26, -0.32),
                (0.08, -0.12),
                (0.08, -1.00),
                (0.24, -1.00)
            ])
        } else if hasReverse && !hasLeft {
            // Compact U-Turn Arrow (max width = [-0.46m .. +0.34m] = 0.80m << 3.20m lane!)
            poly([
                (0.14, 1.55),
                (0.34, 1.55),
                (0.34, -0.68),
                (0.14, -0.92),
                (-0.18, -0.92),
                (-0.36, -0.68),
                (-0.36, 0.12),
                (-0.52, 0.12),
                (-0.26, 0.64),
                (0.00, 0.12),
                (-0.16, 0.12),
                (-0.16, -0.62),
                (0.14, -0.62)
            ])
        } else {
            // Compound Through + Left + Right (single contour, max span = [-0.52m .. +0.52m] = 1.04m << 3.20m lane!)
            poly([
                (0.0, -1.85),
                (0.28, -1.02),
                (0.11, -1.02),
                (0.11, -0.14),
                (0.28, -0.32),
                (0.28, -0.54),
                (0.52, -0.18),
                (0.28, 0.18),
                (0.28, -0.06),
                (0.11, 0.12),
                (0.11, 1.65),
                (-0.11, 1.65),
                (-0.11, 0.12),
                (-0.28, -0.06),
                (-0.28, 0.18),
                (-0.52, -0.18),
                (-0.28, -0.54),
                (-0.28, -0.32),
                (-0.11, -0.14),
                (-0.11, -1.02),
                (-0.28, -1.02)
            ])
        }

        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Erected 3D Standing Cantilever Traffic Light Mast (`Cây đèn đỏ dựng 3D`) on the Map!
    /// Scaled properly in screen points (`invZoom`) + meters (`ppm`) so every signalized intersection
    /// displays a crisp, unmistakable 3D metallic pole, overhang arm, hooded signal box & glowing Red/Amber/Green lenses!
    private func draw3DStandingMapTrafficLight(
        ctx: CGContext,
        at pt: CGPoint,
        invZoom: CGFloat,
        ppm: CGFloat,
        armDir: CGFloat,
        alpha: CGFloat
    ) {
        let u = max(0.76 * invZoom, min(1.55 * invZoom, 0.16 * ppm))
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.translateBy(x: pt.x, y: pt.y)

        // 1. Diagonal 3D Ground Cast Shadow across sidewalk
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(2.2 * u)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: .zero)
        ctx.addLine(to: CGPoint(x: 7.5 * u, y: 3.6 * u))
        ctx.addLine(to: CGPoint(x: 7.5 * u + armDir * 7.0 * u, y: 4.8 * u))
        ctx.strokePath()

        // 2. Concrete Pedestal Base Flange
        ctx.setFillColor(UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 0.96).cgColor)
        ctx.fillEllipse(in: CGRect(x: -2.6 * u, y: -1.2 * u, width: 5.2 * u, height: 2.4 * u))

        // 3. 3D Cylindrical Galvanized Steel Mast + Overhang Cantilever Arm + Tension Stay
        let mastTopY = -20.5 * u
        let armEndX = armDir * 12.0 * u
        let armEndY = -21.2 * u

        // Dark 3D pole shadow edge
        ctx.setStrokeColor(UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.98).cgColor)
        ctx.setLineWidth(2.4 * u)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: .zero)
        ctx.addLine(to: CGPoint(x: 0, y: mastTopY))
        ctx.addLine(to: CGPoint(x: armEndX, y: armEndY))
        ctx.strokePath()

        // Metallic silver 3D pole highlight
        ctx.setStrokeColor(UIColor(red: 186/255, green: 198/255, blue: 214/255, alpha: 0.98).cgColor)
        ctx.setLineWidth(1.25 * u)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: -0.35 * u, y: -0.5 * u))
        ctx.addLine(to: CGPoint(x: -0.35 * u, y: mastTopY))
        ctx.addLine(to: CGPoint(x: armEndX, y: armEndY - 0.3 * u))
        ctx.strokePath()

        // Diagonal corner knee-brace between pole & cantilever arm
        ctx.setStrokeColor(UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(1.0 * u)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: mastTopY + 3.8 * u))
        ctx.addLine(to: CGPoint(x: armDir * 3.8 * u, y: mastTopY + 0.2 * u))
        ctx.strokePath()

        // 4. 3D Extruded Dark Signal Head Housing mounted on cantilever arm
        let headCenter = CGPoint(x: armDir * 8.6 * u, y: armEndY + 0.4 * u)
        let boxW = 5.4 * u
        let boxH = 12.2 * u
        let boxRect = CGRect(x: headCenter.x - boxW * 0.5, y: headCenter.y - boxH * 0.32, width: boxW, height: boxH)

        // 3D depth side bevel + white retroreflective border plate (Vietnamese signal backboard!)
        let backPlate = boxRect.insetBy(dx: -0.8 * u, dy: -0.8 * u)
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.98).cgColor)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(0.85 * u)
        ctx.addPath(UIBezierPath(roundedRect: backPlate, cornerRadius: 1.8 * u).cgPath)
        ctx.drawPath(using: .fillStroke)

        // 5. Three Vivid Glowing 3D LED Signal Lenses (Red, Amber, Emerald Green)
        let lensR = 1.45 * u
        let redY = boxRect.minY + 2.3 * u
        let ambY = boxRect.midY
        let grnY = boxRect.maxY - 2.3 * u

        // Soft red signal halo so traffic lights pop clearly on 3D map
        ctx.setFillColor(UIColor(red: 255/255, green: 59/255, blue: 48/255, alpha: 0.34).cgColor)
        ctx.fillEllipse(in: CGRect(x: headCenter.x - lensR * 2.1, y: redY - lensR * 2.1, width: lensR * 4.2, height: lensR * 4.2))

        ctx.setFillColor(UIColor(red: 255/255, green: 59/255, blue: 48/255, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: headCenter.x - lensR, y: redY - lensR, width: lensR * 2, height: lensR * 2))

        ctx.setFillColor(UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: headCenter.x - lensR, y: ambY - lensR, width: lensR * 2, height: lensR * 2))

        ctx.setFillColor(UIColor(red: 34/255, green: 197/255, blue: 94/255, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: CGRect(x: headCenter.x - lensR, y: grnY - lensR, width: lensR * 2, height: lensR * 2))

        ctx.restoreGState()
    }

    /// Thread-safe CoreText centered label helper for 3D Map Signposts (runs safely on MapKit background worker threads!)
    private func drawCenteredCoreText(_ text: String, fontName: String = "HelveticaNeue-Bold", fontSize: CGFloat, color: CGColor, at center: CGPoint, in ctx: CGContext) {
        let ctFont = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let capOffset = (ascent - descent) * 0.38

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.textMatrix = .identity
        ctx.setTextDrawingMode(.fill)
        ctx.textPosition = CGPoint(x: -width * 0.5, y: -capOffset)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Renders Authentic Vietnamese QCVN 41:2019 3D Standing Roadside Traffic Signposts Directly on the Map!
    private func drawMapVietnameseSignPost(
        ctx: CGContext,
        at pt: CGPoint,
        kind: MapVnSignKind,
        invZoom: CGFloat,
        isDark: Bool
    ) {
        let u = 1.0 * invZoom
        let r: CGFloat = 8.8 * u
        let poleH: CGFloat = 10.5 * u
        let center = CGPoint(x: pt.x, y: pt.y - poleH - r * 0.85)
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2.0, height: r * 2.0)

        let qcvnRed = UIColor(red: 225/255, green: 29/255, blue: 36/255, alpha: 1.0).cgColor
        let qcvnBlue = UIColor(red: 2/255, green: 102/255, blue: 190/255, alpha: 1.0).cgColor
        let qcvnAmber = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 1.0).cgColor
        let pureWhite = UIColor.white.cgColor
        let pureBlack = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0).cgColor

        ctx.saveGState()

        // 1. Ground shadow + 3D metallic signpost mast
        ctx.setFillColor(UIColor.black.withAlphaComponent(isDark ? 0.38 : 0.24).cgColor)
        ctx.fillEllipse(in: CGRect(x: pt.x - 3.6 * u, y: pt.y - 1.3 * u, width: 7.2 * u, height: 2.6 * u))

        ctx.setStrokeColor(UIColor(red: 71/255, green: 85/255, blue: 105/255, alpha: 0.96).cgColor)
        ctx.setLineWidth(2.1 * u)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: pt)
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + r * 0.6))
        ctx.strokePath()

        ctx.setStrokeColor(UIColor(red: 203/255, green: 213/255, blue: 225/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(0.95 * u)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: pt.x - 0.3 * u, y: pt.y))
        ctx.addLine(to: CGPoint(x: center.x - 0.3 * u, y: center.y + r * 0.6))
        ctx.strokePath()

        func drawRedProhibitionDisc() {
            ctx.setFillColor(pureWhite)
            ctx.fillEllipse(in: rect.insetBy(dx: -0.9 * u, dy: -0.9 * u))
            ctx.setFillColor(pureWhite)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(qcvnRed)
            ctx.setLineWidth(2.5 * u)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1.25 * u, dy: 1.25 * u))
        }

        func drawRedDiagonalSlash() {
            ctx.setStrokeColor(qcvnRed)
            ctx.setLineWidth(2.2 * u)
            ctx.setLineCap(.butt)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x - r * 0.56, y: center.y - r * 0.56))
            ctx.addLine(to: CGPoint(x: center.x + r * 0.56, y: center.y + r * 0.56))
            ctx.strokePath()
        }

        func drawWarningTriangle(inverted: Bool = false) {
            let triR = r * 1.12
            let pTop = CGPoint(x: center.x, y: center.y + (inverted ? triR * 0.95 : -triR * 0.95))
            let pL = CGPoint(x: center.x - triR * 0.96, y: center.y + (inverted ? -triR * 0.65 : triR * 0.72))
            let pR = CGPoint(x: center.x + triR * 0.96, y: center.y + (inverted ? -triR * 0.65 : triR * 0.72))
            ctx.setFillColor(inverted ? pureWhite : qcvnAmber)
            ctx.setStrokeColor(qcvnRed)
            ctx.setLineWidth(2.2 * u)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: pTop)
            ctx.addLine(to: pR)
            ctx.addLine(to: pL)
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }

        // 2. Crisp Vector QCVN 41:2019 Sign Plate
        switch kind {
        case .speedLimit(let spd):
            drawRedProhibitionDisc()
            let fSize: CGFloat = (spd >= 100 ? 6.8 : 8.2) * u
            drawCenteredCoreText("\(spd)", fontSize: fSize, color: pureBlack, at: center, in: ctx)

        case .noEntry:
            ctx.setFillColor(pureWhite)
            ctx.fillEllipse(in: rect.insetBy(dx: -0.9 * u, dy: -0.9 * u))
            ctx.setFillColor(qcvnRed)
            ctx.fillEllipse(in: rect)
            ctx.setFillColor(pureWhite)
            ctx.fill(CGRect(x: center.x - r * 0.64, y: center.y - r * 0.20, width: r * 1.28, height: r * 0.40))

        case .noLeftTurn, .noRightTurn:
            drawRedProhibitionDisc()
            let dir: CGFloat = (kind == .noLeftTurn) ? -1.0 : 1.0
            ctx.setStrokeColor(pureBlack)
            ctx.setLineWidth(1.8 * u)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x - dir * 1.2 * u, y: center.y + 3.8 * u))
            ctx.addLine(to: CGPoint(x: center.x - dir * 1.2 * u, y: center.y - 1.6 * u))
            ctx.addLine(to: CGPoint(x: center.x + dir * 3.2 * u, y: center.y - 1.6 * u))
            ctx.strokePath()
            ctx.setFillColor(pureBlack)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x + dir * 4.4 * u, y: center.y - 1.6 * u))
            ctx.addLine(to: CGPoint(x: center.x + dir * 1.8 * u, y: center.y - 3.6 * u))
            ctx.addLine(to: CGPoint(x: center.x + dir * 1.8 * u, y: center.y + 0.4 * u))
            ctx.closePath()
            ctx.fillPath()
            drawRedDiagonalSlash()

        case .noUTurn:
            drawRedProhibitionDisc()
            ctx.setStrokeColor(pureBlack)
            ctx.setLineWidth(1.7 * u)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x + 2.2 * u, y: center.y + 3.4 * u))
            ctx.addLine(to: CGPoint(x: center.x + 2.2 * u, y: center.y - 0.8 * u))
            ctx.addArc(center: CGPoint(x: center.x, y: center.y - 0.8 * u), radius: 2.2 * u, startAngle: 0, endAngle: .pi, clockwise: true)
            ctx.addLine(to: CGPoint(x: center.x - 2.2 * u, y: center.y + 2.4 * u))
            ctx.strokePath()
            drawRedDiagonalSlash()

        case .noMoto, .noCars:
            drawRedProhibitionDisc()
            let label = (kind == .noMoto) ? "XM" : "ÔTÔ"
            drawCenteredCoreText(label, fontSize: (kind == .noMoto ? 6.4 : 5.4) * u, color: pureBlack, at: center, in: ctx)
            drawRedDiagonalSlash()

        case .noStopping:
            ctx.setFillColor(pureWhite)
            ctx.fillEllipse(in: rect.insetBy(dx: -0.8 * u, dy: -0.8 * u))
            ctx.setFillColor(qcvnBlue)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(qcvnRed)
            ctx.setLineWidth(2.3 * u)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1.15 * u, dy: 1.15 * u))
            drawRedDiagonalSlash()
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x + r * 0.56, y: center.y - r * 0.56))
            ctx.addLine(to: CGPoint(x: center.x - r * 0.56, y: center.y + r * 0.56))
            ctx.strokePath()

        case .stop:
            let oct = UIBezierPath()
            for i in 0..<8 {
                let ang = CGFloat(i) * (.pi / 4.0) + (.pi / 8.0)
                let p = CGPoint(x: center.x + cos(ang) * r, y: center.y + sin(ang) * r)
                if i == 0 { oct.move(to: p) } else { oct.addLine(to: p) }
            }
            oct.close()
            ctx.setFillColor(qcvnRed)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.5 * u)
            ctx.addPath(oct.cgPath)
            ctx.drawPath(using: .fillStroke)
            drawCenteredCoreText("STOP", fontSize: 5.2 * u, color: pureWhite, at: center, in: ctx)

        case .giveWay:
            drawWarningTriangle(inverted: true)

        case .roundabout:
            ctx.setFillColor(pureWhite)
            ctx.fillEllipse(in: rect.insetBy(dx: -0.8 * u, dy: -0.8 * u))
            ctx.setFillColor(qcvnBlue)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.7 * u)
            ctx.setLineCap(.round)
            for k in 0..<3 {
                let a0 = CGFloat(k) * (2.0 * .pi / 3.0)
                ctx.beginPath()
                ctx.addArc(center: center, radius: r * 0.50, startAngle: a0, endAngle: a0 + 1.35, clockwise: false)
                ctx.strokePath()
            }

        case .laneAllocation:
            let box = CGRect(x: center.x - r * 1.15, y: center.y - r * 0.85, width: r * 2.30, height: r * 1.70)
            ctx.setFillColor(qcvnBlue)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.4 * u)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 2.2 * u).cgPath)
            ctx.drawPath(using: .fillStroke)
            // Dashed lane divider + upward arrows inside blue R.412 board
            ctx.setLineWidth(1.1 * u)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x, y: box.minY + 2.2 * u))
            ctx.addLine(to: CGPoint(x: center.x, y: box.maxY - 2.2 * u))
            ctx.strokePath()
            for offX in [-r * 0.55, r * 0.55] {
                let ax = center.x + offX
                ctx.beginPath()
                ctx.move(to: CGPoint(x: ax, y: box.maxY - 2.6 * u))
                ctx.addLine(to: CGPoint(x: ax, y: box.minY + 3.4 * u))
                ctx.move(to: CGPoint(x: ax - 2.0 * u, y: box.minY + 5.6 * u))
                ctx.addLine(to: CGPoint(x: ax, y: box.minY + 3.0 * u))
                ctx.addLine(to: CGPoint(x: ax + 2.0 * u, y: box.minY + 5.6 * u))
                ctx.strokePath()
            }

        case .pedestrianCrossing:
            let box = CGRect(x: center.x - r * 0.92, y: center.y - r * 0.92, width: r * 1.84, height: r * 1.84)
            ctx.setFillColor(qcvnBlue)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.3 * u)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 2.0 * u).cgPath)
            ctx.drawPath(using: .fillStroke)
            ctx.setFillColor(pureWhite)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x, y: box.minY + 2.2 * u))
            ctx.addLine(to: CGPoint(x: box.maxX - 2.0 * u, y: box.maxY - 2.2 * u))
            ctx.addLine(to: CGPoint(x: box.minX + 2.0 * u, y: box.maxY - 2.2 * u))
            ctx.closePath()
            ctx.fillPath()
            // Person silhouette dot + bars
            ctx.setFillColor(pureBlack)
            ctx.fillEllipse(in: CGRect(x: center.x - 1.1 * u, y: center.y - 1.8 * u, width: 2.2 * u, height: 2.2 * u))
            ctx.fill(CGRect(x: center.x - 1.0 * u, y: center.y + 0.6 * u, width: 2.0 * u, height: 3.5 * u))

        case .sharpCurveLeft, .sharpCurveRight:
            drawWarningTriangle()
            let dir: CGFloat = (kind == .sharpCurveLeft) ? -1.0 : 1.0
            ctx.setStrokeColor(pureBlack)
            ctx.setLineWidth(1.7 * u)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: center.x - dir * 1.0 * u, y: center.y + 4.2 * u))
            ctx.addLine(to: CGPoint(x: center.x - dir * 1.0 * u, y: center.y + 0.4 * u))
            ctx.addLine(to: CGPoint(x: center.x + dir * 2.6 * u, y: center.y - 1.4 * u))
            ctx.strokePath()

        case .intersectionAhead, .speedBump:
            drawWarningTriangle()
            drawCenteredCoreText(kind == .speedBump ? "︵" : "+", fontSize: 8.0 * u, color: pureBlack, at: CGPoint(x: center.x, y: center.y + 1.5 * u), in: ctx)

        case .speedCamera(let spdOpt):
            let box = CGRect(x: center.x - r * 1.05, y: center.y - r * 1.05, width: r * 2.10, height: r * 2.10)
            ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0).cgColor)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.5 * u)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 3.0 * u).cgPath)
            ctx.drawPath(using: .fillStroke)
            let txt = spdOpt != nil ? "CAM \(spdOpt!)" : "CAM"
            drawCenteredCoreText(txt, fontSize: (spdOpt != nil ? 4.8 : 6.0) * u, color: pureBlack, at: center, in: ctx)

        case .redLightCamera:
            let box = CGRect(x: center.x - r * 1.05, y: center.y - r * 1.05, width: r * 2.10, height: r * 2.10)
            ctx.setFillColor(qcvnRed)
            ctx.setStrokeColor(pureWhite)
            ctx.setLineWidth(1.5 * u)
            ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 3.0 * u).cgPath)
            ctx.drawPath(using: .fillStroke)
            drawCenteredCoreText("CAM", fontSize: 5.8 * u, color: pureWhite, at: center, in: ctx)
        }

        ctx.restoreGState()
    }

    private func strokePolyline(_ pts: [CGPoint], in ctx: CGContext) {
        guard pts.count >= 2 else { return }
        ctx.beginPath()
        ctx.move(to: pts[0])
        for i in 1..<pts.count {
            ctx.addLine(to: pts[i])
        }
        ctx.strokePath()
    }
}

// MARK: - Tapped Map Place Pin Annotation
final class TappedPlaceAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(coordinate: CLLocationCoordinate2D, title: String) {
        self.coordinate = coordinate
        self.title = title
        super.init()
    }
}

// MARK: - GOFA-Style Bottom Place Detail Card
final class GofaPlaceCardView: UIView {
    var onClose: (() -> Void)?
    var onToggleFavorite: (() -> Void)?
    var onViewDirections: (() -> Void)?
    var onOpenGoogleMaps: (() -> Void)?

    private let titleLabel = UILabel()
    private let closeBtn = UIButton(type: .system)
    private let pinCircle = UIView()
    private let pinIcon = UIImageView()
    private let addressLabel = UILabel()
    private let favoriteBtn = UIButton(type: .system)
    private let directionsBtn = UIButton(type: .system)
    private let googleMapsBtn = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        backgroundColor = AppTheme.dynamic(
            light: .white,
            dark: UIColor(red: 21/255, green: 27/255, blue: 38/255, alpha: 1.0)
        )
        layer.cornerRadius = 26
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: -4)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = AppleFont.sf(21, weight: .bold)
        titleLabel.textColor = AppTheme.textPrimary
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        let xCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        closeBtn.setImage(UIImage(systemName: "xmark", withConfiguration: xCfg), for: .normal)
        closeBtn.tintColor = AppTheme.textSecondary
        closeBtn.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

        pinCircle.translatesAutoresizingMaskIntoConstraints = false
        pinCircle.backgroundColor = AppTheme.dynamic(
            light: UIColor(red: 209/255, green: 250/255, blue: 229/255, alpha: 1.0),
            dark: UIColor(red: 6/255, green: 78/255, blue: 59/255, alpha: 1.0)
        )
        pinCircle.layer.cornerRadius = 21

        pinIcon.translatesAutoresizingMaskIntoConstraints = false
        let pCfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        pinIcon.image = UIImage(systemName: "mappin.and.ellipse", withConfiguration: pCfg)
        pinIcon.tintColor = AppTheme.dynamic(
            light: UIColor(red: 0/255, green: 107/255, blue: 62/255, alpha: 1.0),
            dark: UIColor(red: 52/255, green: 211/255, blue: 153/255, alpha: 1.0)
        )
        pinIcon.contentMode = .scaleAspectFit
        pinCircle.addSubview(pinIcon)

        addressLabel.translatesAutoresizingMaskIntoConstraints = false
        addressLabel.font = AppleFont.sf(14.5, weight: .regular)
        addressLabel.textColor = AppTheme.textSecondary
        addressLabel.numberOfLines = 2
        addressLabel.lineBreakMode = .byTruncatingTail

        favoriteBtn.translatesAutoresizingMaskIntoConstraints = false
        let sCfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        favoriteBtn.setImage(UIImage(systemName: "star", withConfiguration: sCfg), for: .normal)
        favoriteBtn.tintColor = AppTheme.textSecondary
        favoriteBtn.addTarget(self, action: #selector(handleFavorite), for: .touchUpInside)

        directionsBtn.translatesAutoresizingMaskIntoConstraints = false
        var dirCfg = UIButton.Configuration.filled()
        dirCfg.title = "Xem đường đi"
        dirCfg.baseBackgroundColor = UIColor(red: 0/255, green: 107/255, blue: 62/255, alpha: 1.0)
        dirCfg.baseForegroundColor = .white
        dirCfg.cornerStyle = .capsule
        dirCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 16, weight: .bold)
        directionsBtn.configuration = dirCfg
        directionsBtn.addTarget(self, action: #selector(handleDirections), for: .touchUpInside)

        googleMapsBtn.translatesAutoresizingMaskIntoConstraints = false
        var gmCfg = UIButton.Configuration.filled()
        gmCfg.title = "Dẫn đường bằng Google Maps"
        gmCfg.baseBackgroundColor = UIColor(red: 11/255, green: 13/255, blue: 18/255, alpha: 1.0)
        gmCfg.baseForegroundColor = UIColor(red: 247/255, green: 233/255, blue: 206/255, alpha: 1.0)
        gmCfg.cornerStyle = .capsule
        gmCfg.background.strokeColor = UIColor(red: 200/255, green: 170/255, blue: 110/255, alpha: 1.0)
        gmCfg.background.strokeWidth = 1.4
        gmCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 15.5, weight: .semibold)
        googleMapsBtn.configuration = gmCfg
        googleMapsBtn.addTarget(self, action: #selector(handleGoogleMaps), for: .touchUpInside)

        addSubview(titleLabel)
        addSubview(closeBtn)
        addSubview(pinCircle)
        addSubview(addressLabel)
        addSubview(favoriteBtn)
        addSubview(directionsBtn)
        addSubview(googleMapsBtn)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -10),

            closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            closeBtn.widthAnchor.constraint(equalToConstant: 32),
            closeBtn.heightAnchor.constraint(equalToConstant: 32),

            pinCircle.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            pinCircle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            pinCircle.widthAnchor.constraint(equalToConstant: 42),
            pinCircle.heightAnchor.constraint(equalToConstant: 42),

            pinIcon.centerXAnchor.constraint(equalTo: pinCircle.centerXAnchor),
            pinIcon.centerYAnchor.constraint(equalTo: pinCircle.centerYAnchor),
            pinIcon.widthAnchor.constraint(equalToConstant: 21),
            pinIcon.heightAnchor.constraint(equalToConstant: 21),

            addressLabel.centerYAnchor.constraint(equalTo: pinCircle.centerYAnchor),
            addressLabel.leadingAnchor.constraint(equalTo: pinCircle.trailingAnchor, constant: 14),
            addressLabel.trailingAnchor.constraint(equalTo: favoriteBtn.leadingAnchor, constant: -10),

            favoriteBtn.centerYAnchor.constraint(equalTo: pinCircle.centerYAnchor),
            favoriteBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            favoriteBtn.widthAnchor.constraint(equalToConstant: 36),
            favoriteBtn.heightAnchor.constraint(equalToConstant: 36),

            directionsBtn.topAnchor.constraint(equalTo: pinCircle.bottomAnchor, constant: 20),
            directionsBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            directionsBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            directionsBtn.heightAnchor.constraint(equalToConstant: 50),

            googleMapsBtn.topAnchor.constraint(equalTo: directionsBtn.bottomAnchor, constant: 10),
            googleMapsBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            googleMapsBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            googleMapsBtn.heightAnchor.constraint(equalToConstant: 50),
            googleMapsBtn.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -14)
        ])
    }

    func configure(title: String, address: String, isFavorite: Bool) {
        titleLabel.text = title
        addressLabel.text = address
        let sCfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        favoriteBtn.setImage(UIImage(systemName: isFavorite ? "star.fill" : "star", withConfiguration: sCfg), for: .normal)
        favoriteBtn.tintColor = isFavorite ? UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0) : AppTheme.textSecondary
    }

    @objc private func handleClose() { onClose?() }
    @objc private func handleFavorite() { onToggleFavorite?() }
    @objc private func handleDirections() { onViewDirections?() }
    @objc private func handleGoogleMaps() { onOpenGoogleMaps?() }
}
