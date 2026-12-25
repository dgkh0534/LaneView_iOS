import UIKit
import MapKit
import CoreLocation
import CoreText

// MARK: - GOFA SuperMap HD Overlay (Precomputed Z15 Tiles, Thread-Safe Snapshot)
/// High-definition lane-level vector overlay backed by precomputed Slippy Map Z15 tiles
/// from `LaneTileCacheManager`. Zero heavy geometry/offset computation happens on draw().
final class SuperMapHdOverlay: NSObject, MKOverlay {
    let tiles: [PrecomputedHdTile]
    let isDarkMode: Bool
    let navTurnDirection: Int
    let navTurnDistanceMeters: Int?
    let userCoordinate: CLLocationCoordinate2D?
    let userCourseDeg: Double
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(
        tiles: [PrecomputedHdTile],
        isDarkMode: Bool,
        navTurnDirection: Int = 0,
        navTurnDistanceMeters: Int? = nil,
        userCoordinate: CLLocationCoordinate2D? = nil,
        userCourseDeg: Double = 0
    ) {
        self.tiles = tiles
        self.isDarkMode = isDarkMode
        self.navTurnDirection = navTurnDirection
        self.navTurnDistanceMeters = navTurnDistanceMeters
        self.userCoordinate = userCoordinate
        self.userCourseDeg = userCourseDeg

        var unionRect = MKMapRect.null
        var refLat: Double = userCoordinate?.latitude ?? 10.8231
        var hasRefLat = false

        for tile in tiles {
            for surf in tile.roadSurfaces {
                for c in surf.coordinates {
                    if !hasRefLat {
                        refLat = c.latitude
                        hasRefLat = true
                    }
                    let pt = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude))
                    let r = MKMapRect(x: pt.x, y: pt.y, width: 0, height: 0)
                    unionRect = unionRect.isNull ? r : unionRect.union(r)
                }
            }
            for cw in tile.crosswalks {
                let pt = MKMapPoint(CLLocationCoordinate2D(latitude: cw.coordinate.latitude, longitude: cw.coordinate.longitude))
                let r = MKMapRect(x: pt.x, y: pt.y, width: 0, height: 0)
                unionRect = unionRect.isNull ? r : unionRect.union(r)
            }
        }

        if unionRect.isNull {
            let fallback = userCoordinate ?? CLLocationCoordinate2D(latitude: 10.8231, longitude: 106.6297)
            let pt = MKMapPoint(fallback)
            unionRect = MKMapRect(x: pt.x - 1000, y: pt.y - 1000, width: 2000, height: 2000)
            self.boundingMapRect = unionRect
            self.coordinate = fallback
        } else {
            let padMapPts = MKMapPointsPerMeterAtLatitude(refLat) * 90.0
            let padded = unionRect.insetBy(dx: -padMapPts, dy: -padMapPts)
            self.boundingMapRect = padded
            self.coordinate = MKMapPoint(x: padded.midX, y: padded.midY).coordinate
        }
        super.init()
    }
}

// MARK: - GOFA SuperMap HD 60 FPS Renderer
/// Renders strictly ordered Z-Index layers from precomputed Slippy Z15 tiles:
/// Base Map -> Monolithic Asphalt (#2A303C, butt caps + 20m taper polygons)
/// -> Detailed Lane Dividers (zoomLevel >= 16.5)
/// -> Crosswalks, Stop Lines & Painted Lane Arrows (zoomLevel >= 16.5)
/// -> Glowing Cyan Guidance Path (< 200m to maneuver)
/// -> Road Name Labels (2.0pt #1C2029 CoreText halo)
/// -> MapKit Vehicle Puck Annotation (rendered above overlay).
final class SuperMapHdOverlayRenderer: MKOverlayRenderer {
    private let hdOverlay: SuperMapHdOverlay

    private struct RenderSurface {
        let mapPoints: [MKMapPoint]
        let taperPolygonMapPoints: [MKMapPoint]
        let widthM: CGFloat
        let layer: Int
        let isBridge: Bool
        let isTunnel: Bool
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

    private let sortedLayerBuckets: [Int]
    private let surfacesByLayer: [Int: [RenderSurface]]
    private let dividersByLayer: [Int: [RenderDivider]]
    private let arrowsByLayer: [Int: [RenderArrow]]
    private let crosswalksByLayer: [Int: [RenderCrosswalk]]
    private let labelsByLayer: [Int: [RenderLabel]]
    private let guidanceLanesByLayer: [Int: [RenderGuidanceLane]]

    init(overlay: SuperMapHdOverlay) {
        self.hdOverlay = overlay

        var seenSurfaceIds = Set<Int64>()
        var seenArrowKeys = Set<String>()
        var seenCrosswalkIds = Set<Int64>()
        var seenLabelIds = Set<Int64>()
        var seenCenterlineKeys = Set<String>()

        var surfMap: [Int: [RenderSurface]] = [:]
        var divMap: [Int: [RenderDivider]] = [:]
        var arrMap: [Int: [RenderArrow]] = [:]
        var cwMap: [Int: [RenderCrosswalk]] = [:]
        var lblMap: [Int: [RenderLabel]] = [:]
        var guideMap: [Int: [RenderGuidanceLane]] = [:]
        var allLayers = Set<Int>()

        let shouldComputeGuidance = (overlay.navTurnDirection != 0)
            && ((overlay.navTurnDistanceMeters ?? 999) <= 200)
            && (overlay.userCoordinate != nil)

        var candidateCenterlines: [PrecomputedLaneCenterline] = []

        for tile in overlay.tiles {
            var tileAcceptedRoadIds = Set<Int64>()

            for s in tile.roadSurfaces where s.coordinates.count >= 2 {
                if !seenSurfaceIds.insert(s.roadId).inserted { continue }
                tileAcceptedRoadIds.insert(s.roadId)
                let grade = Self.effectiveGrade(layer: s.layer, isBridge: s.isBridge, isTunnel: s.isTunnel)
                allLayers.insert(grade)
                let mps = s.coordinates.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                let taperMps = s.taperPolygonCoords.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
                surfMap[grade, default: []].append(RenderSurface(
                    mapPoints: mps,
                    taperPolygonMapPoints: taperMps,
                    widthM: CGFloat(max(3.5, s.widthM)),
                    layer: grade,
                    isBridge: s.isBridge || grade > 0,
                    isTunnel: s.isTunnel || grade < 0
                ))
            }

            for d in tile.laneDividers where d.coordinates.count >= 2 {
                guard tileAcceptedRoadIds.contains(d.roadId) else { continue }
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
                // Compass bearing (0=N, 90=E) to CoreGraphics screen angle (0=+X East, +pi/2=+Y South)
                let screenAngleRad = CGFloat((cw.tangentDeg - 90.0) * .pi / 180.0)
                cwMap[grade, default: []].append(RenderCrosswalk(
                    mapPoint: MKMapPoint(CLLocationCoordinate2D(latitude: cw.coordinate.latitude, longitude: cw.coordinate.longitude)),
                    angleRad: screenAngleRad,
                    roadWidthM: CGFloat(max(3.5, cw.roadWidthM)),
                    isOneWay: cw.isOneWay,
                    isTrafficSignal: cw.isTrafficSignal,
                    layer: grade,
                    isBridge: cw.isBridge || grade > 0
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

        // Select matching target lane for Glowing Cyan Guidance Path (< 200m to maneuver)
        if shouldComputeGuidance, let userCoord = overlay.userCoordinate {
            let matching = Self.selectGuidanceCenterlines(
                from: candidateCenterlines,
                userCoord: userCoord,
                userCourseDeg: overlay.userCourseDeg,
                turnDirection: overlay.navTurnDirection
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

        self.sortedLayerBuckets = allLayers.sorted()
        self.surfacesByLayer = surfMap
        self.dividersByLayer = divMap
        self.arrowsByLayer = arrMap
        self.crosswalksByLayer = cwMap
        self.labelsByLayer = lblMap
        self.guidanceLanesByLayer = guideMap
        super.init(overlay: overlay)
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
            // Check turn_permissions compatibility with upcoming maneuver
            let matchesTurn: Bool
            if turnDirection < 0 {
                matchesTurn = cl.turnPermissions.contains { $0.contains("left") || $0 == "reverse" }
            } else if turnDirection > 0 {
                matchesTurn = cl.turnPermissions.contains { $0.contains("right") }
            } else {
                matchesTurn = cl.turnPermissions.contains { $0 == "through" || $0 == "none" }
            }
            guard matchesTurn else { continue }

            // Check heading alignment (< 52 deg)
            var hDiff = abs(cl.bearingDeg - userCourseDeg).truncatingRemainder(dividingBy: 360.0)
            if hDiff > 180.0 { hDiff = 360.0 - hDiff }
            guard hDiff <= 52.0 else { continue }

            // Find min distance to user coordinate (within 150m guidance corridor)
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

    // MARK: - 60 FPS CoreGraphics / CoreText Draw Pass
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard !sortedLayerBuckets.isEmpty else { return }

        // Exact Mercator Zoom Level from MKZoomScale (spec gate: zoomLevel >= 16.5 for detailed lane markings)
        let zoomLevel = log2(max(1e-9, Double(zoomScale) * MKMapSize.world.width / 256.0))
        guard zoomLevel >= 15.0 else { return }

        let refCoord = hdOverlay.coordinate
        let mpA = MKMapPoint(refCoord)
        let mpB = MKMapPoint(CLLocationCoordinate2D(latitude: refCoord.latitude + 0.0001, longitude: refCoord.longitude))
        let ptA = point(for: mpA)
        let ptB = point(for: mpB)
        let ptsPerMeter = CGFloat(hypot(ptB.x - ptA.x, ptB.y - ptA.y) / 11.132)
        guard ptsPerMeter > 0.0001 else { return }

        let isDark = hdOverlay.isDarkMode
        let showDetailedLanes = (zoomLevel >= 16.5)
        let detailAlpha: CGFloat = showDetailedLanes
            ? CGFloat(min(1.0, max(0.35, (zoomLevel - 16.3) / 0.65)))
            : 0.0
        let surfaceAlpha: CGFloat = CGFloat(min(1.0, max(0.0, (zoomLevel - 15.0) / 0.75)))

        // Exact spec palette: Monolithic Asphalt `#2A303C` (dark) / clean cartographic slate (light)
        let asphaltColor = isDark
            ? UIColor(red: 42/255, green: 48/255, blue: 60/255, alpha: surfaceAlpha).cgColor
            : UIColor(red: 141/255, green: 149/255, blue: 163/255, alpha: surfaceAlpha).cgColor
        let bridgeShadowColor = UIColor(red: 10/255, green: 14/255, blue: 24/255, alpha: (isDark ? 0.36 : 0.24) * surfaceAlpha).cgColor
        let edgeSolidWhite = isDark
            ? UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.78 * detailAlpha).cgColor
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.94 * detailAlpha).cgColor
        let dashedWhite = UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.90 * detailAlpha).cgColor
        let doubleYellow = UIColor(red: 250/255, green: 204/255, blue: 21/255, alpha: 0.92 * detailAlpha).cgColor
        let tunnelAsphalt = UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.22 * surfaceAlpha).cgColor
        let tunnelDash = UIColor(red: 139/255, green: 92/255, blue: 246/255, alpha: 0.72 * surfaceAlpha).cgColor

        func toCG(_ mps: [MKMapPoint]) -> [CGPoint] {
            mps.map { point(for: $0) }
        }

        // Strict Bottom-to-Top Z-Index by OSM `layer` / `bridge=yes`
        // Order per layer: Asphalt -> Lane Dividers -> Crosswalks -> Arrows -> Glowing Cyan Guidance -> Road Labels
        for grade in sortedLayerBuckets {
            // 1. MONOLITHIC ROAD ASPHALT SURFACE (`road-asphalt-surface`: butt caps, round joins, zero pill artifacts!)
            if let surfaces = surfacesByLayer[grade], !surfaces.isEmpty {
                // Soft drop shadow beneath elevated bridges/overpasses
                if grade > 0 {
                    ctx.saveGState()
                    ctx.setStrokeColor(bridgeShadowColor)
                    ctx.setLineCap(.butt)
                    ctx.setLineJoin(.round)
                    for surf in surfaces {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.setLineWidth(max(1.0, (surf.widthM + 1.35) * ptsPerMeter))
                        strokePolyline(pts, in: ctx)
                    }
                    ctx.restoreGState()
                }

                ctx.saveGState()
                let fillCol = (grade < 0) ? tunnelAsphalt : asphaltColor
                ctx.setStrokeColor(fillCol)
                ctx.setFillColor(fillCol)
                ctx.setLineCap(.butt)
                ctx.setLineJoin(.round)

                for surf in surfaces {
                    if !surf.taperPolygonMapPoints.isEmpty {
                        // Smooth 20m tapered asphalt polygon (eliminates rectangular step jumps!)
                        let polyPts = toCG(surf.taperPolygonMapPoints)
                        if polyPts.count >= 3 {
                            ctx.beginPath()
                            ctx.move(to: polyPts[0])
                            for i in 1..<polyPts.count {
                                ctx.addLine(to: polyPts[i])
                            }
                            ctx.closePath()
                            ctx.fillPath()
                        }
                    } else {
                        let pts = toCG(surf.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.setLineWidth(max(1.0, surf.widthM * ptsPerMeter))
                        strokePolyline(pts, in: ctx)
                    }
                }
                ctx.restoreGState()
            }

            // 2. LANE DIVIDERS (`lane-dividers`: only when zoomLevel >= 16.5 for 60 FPS GPU optimization!)
            if let dividers = dividersByLayer[grade], !dividers.isEmpty {
                for div in dividers {
                    if div.kind == .tunnelCenterDashed {
                        let pts = toCG(div.mapPoints)
                        guard pts.count >= 2 else { continue }
                        ctx.saveGState()
                        ctx.setStrokeColor(tunnelDash)
                        ctx.setLineCap(.butt)
                        ctx.setLineJoin(.round)
                        ctx.setLineWidth(max(1.1, 0.42 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [4.0 * ptsPerMeter, 3.5 * ptsPerMeter])
                        strokePolyline(pts, in: ctx)
                        ctx.restoreGState()
                        continue
                    }

                    guard showDetailedLanes else { continue }
                    let pts = toCG(div.mapPoints)
                    guard pts.count >= 2 else { continue }

                    ctx.saveGState()
                    ctx.setLineCap(.butt)
                    ctx.setLineJoin(.round)
                    switch div.kind {
                    case .edgeSolidWhite:
                        ctx.setStrokeColor(edgeSolidWhite)
                        ctx.setLineWidth(max(0.6, 0.22 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [])
                    case .centerDoubleYellow:
                        ctx.setStrokeColor(doubleYellow)
                        ctx.setLineWidth(max(0.7, 0.20 * ptsPerMeter))
                        ctx.setLineDash(phase: 0, lengths: [])
                    case .dashedWhite:
                        ctx.setStrokeColor(dashedWhite)
                        ctx.setLineWidth(max(0.7, 0.24 * ptsPerMeter))
                        // Exact spec `[3, 3]` dash ratio with `.butt` caps
                        ctx.setLineDash(phase: 0, lengths: [3.0 * ptsPerMeter, 3.0 * ptsPerMeter])
                    case .tunnelCenterDashed:
                        break
                    }
                    strokePolyline(pts, in: ctx)
                    ctx.restoreGState()
                }
            }

            // 3. ZEBRA CROSSWALKS, STOP LINES & MINI 3D TRAFFIC SIGNALS (`zoomLevel >= 16.5`)
            if showDetailedLanes, let crosswalks = crosswalksByLayer[grade], !crosswalks.isEmpty {
                for cw in crosswalks {
                    let p = point(for: cw.mapPoint)
                    ctx.saveGState()
                    ctx.translateBy(x: p.x, y: p.y)
                    ctx.rotate(by: cw.angleRad)

                    // Backing asphalt patch so lane dashes don't intersect zebra bars
                    ctx.setFillColor(asphaltColor)
                    let patchLen = 4.8 * ptsPerMeter
                    let patchW = max(2.0, (cw.roadWidthM - 0.5) * ptsPerMeter)
                    ctx.fill(CGRect(x: -patchLen * 0.5, y: -patchW * 0.5, width: patchLen, height: patchW))

                    // Crisp white Zebra Crosswalk bars
                    let usableW = max(1.6, (cw.roadWidthM - 1.0) * ptsPerMeter)
                    let barLen = 3.6 * ptsPerMeter
                    let barW = max(0.8, 0.46 * ptsPerMeter)
                    let step = 0.90 * ptsPerMeter
                    let barCount = max(3, Int((usableW / max(0.5, step)).rounded()))
                    let actualSpan = CGFloat(barCount - 1) * step
                    ctx.setFillColor(UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.94 * detailAlpha).cgColor)
                    for i in 0..<barCount {
                        let yOff = -actualSpan * 0.5 + CGFloat(i) * step
                        ctx.fill(CGRect(x: -barLen * 0.5, y: yOff - barW * 0.5, width: barLen, height: barW))
                    }

                    // Solid white Stop Line upstream of crosswalk
                    let stopThick = max(0.9, 0.50 * ptsPerMeter)
                    let stopX = -3.0 * ptsPerMeter
                    if cw.isOneWay {
                        ctx.fill(CGRect(x: stopX - stopThick * 0.5, y: -patchW * 0.48, width: stopThick, height: patchW * 0.96))
                    } else {
                        ctx.fill(CGRect(x: stopX - stopThick * 0.5, y: 0.05 * ptsPerMeter, width: stopThick, height: patchW * 0.46))
                    }
                    ctx.restoreGState()

                    if cw.isTrafficSignal {
                        let tx = cos(cw.angleRad)
                        let ty = sin(cw.angleRad)
                        let rx = -ty
                        let ry = tx
                        let poleX = p.x - tx * (2.8 * ptsPerMeter) + rx * ((cw.roadWidthM * 0.5 + 2.2) * ptsPerMeter)
                        let poleY = p.y - ty * (2.8 * ptsPerMeter) + ry * ((cw.roadWidthM * 0.5 + 2.2) * ptsPerMeter)
                        drawMiniTrafficSignalPole(ctx: ctx, at: CGPoint(x: poleX, y: poleY), ppm: ptsPerMeter, alpha: detailAlpha)
                    }
                }
            }

            // 4. PAINTED LANE DIRECTION ARROWS (`lane-arrows`: 20m-45m before intersection, `zoomLevel >= 16.5`)
            if showDetailedLanes, let arrows = arrowsByLayer[grade], !arrows.isEmpty {
                for arrow in arrows {
                    let p = point(for: arrow.mapPoint)
                    ctx.saveGState()
                    ctx.translateBy(x: p.x, y: p.y)
                    ctx.rotate(by: arrow.headingRad)
                    drawPaintedLaneArrow(ctx: ctx, token: arrow.token, ppm: ptsPerMeter, alpha: 0.94 * detailAlpha)
                    ctx.restoreGState()
                }
            }

            // 5. GLOWING CYAN GUIDANCE PATH (< 200m to maneuver, steers into matching turn lane)
            if let guideLanes = guidanceLanesByLayer[grade], !guideLanes.isEmpty {
                for gl in guideLanes {
                    let pts = toCG(gl.mapPoints)
                    guard pts.count >= 2 else { continue }
                    drawGlowingGuidancePath(pts: pts, ppm: ptsPerMeter, in: ctx)
                }
            }

            // 6. ROAD NAME LABELS (CoreText thread-safe with 2.0pt `#1C2029` halo)
            if zoomLevel >= 16.0, let labels = labelsByLayer[grade], !labels.isEmpty {
                let invZoom = 1.0 / max(1e-6, zoomScale)
                for lbl in labels {
                    let p = point(for: lbl.mapPoint)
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
        }
    }

    // MARK: - Glowing Cyan Guidance Path (`#00E5FF` multi-pass ribbon)
    private func drawGlowingGuidancePath(pts: [CGPoint], ppm: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)

        // Outer luminous cyan bloom
        ctx.setStrokeColor(UIColor(red: 0/255, green: 229/255, blue: 255/255, alpha: 0.22).cgColor)
        ctx.setLineWidth(max(4.0, 2.75 * ppm))
        strokePolyline(pts, in: ctx)

        // Mid intense cyan corridor
        ctx.setStrokeColor(UIColor(red: 0/255, green: 229/255, blue: 255/255, alpha: 0.48).cgColor)
        ctx.setLineWidth(max(2.4, 1.55 * ppm))
        strokePolyline(pts, in: ctx)

        // Crisp bright neon-white cyan centerline ribbon
        ctx.setStrokeColor(UIColor(red: 186/255, green: 252/255, blue: 255/255, alpha: 0.92).cgColor)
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

        // Align label along road tangent and auto-flip so it is NEVER upside down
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
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.95).cgColor
        let fillColor = isDark
            ? UIColor(red: 241/255, green: 245/255, blue: 249/255, alpha: 0.98).cgColor
            : UIColor(red: 30/255, green: 41/255, blue: 59/255, alpha: 0.96).cgColor

        ctx.saveGState()
        ctx.translateBy(x: pt.x, y: pt.y)
        ctx.rotate(by: angleRad)
        ctx.scaleBy(x: 1.0, y: -1.0) // Flip to Y-up for CoreText
        ctx.textMatrix = .identity

        let drawOrigin = CGPoint(x: -bounds.width * 0.5, y: -bounds.height * 0.30)

        // Pass 1: 2.0pt halo (`lineWidth = 4.0 * invZoom` splits 2.0pt outside glyph contour)
        ctx.setTextDrawingMode(.stroke)
        ctx.setLineJoin(.round)
        ctx.setLineWidth((textHaloWidth * 2.0) * invZoom)
        ctx.setStrokeColor(haloColor)
        ctx.textPosition = drawOrigin
        CTLineDraw(line, ctx)

        // Pass 2: Crisp foreground text fill
        ctx.setTextDrawingMode(.fill)
        ctx.setFillColor(fillColor)
        ctx.textPosition = drawOrigin
        CTLineDraw(line, ctx)

        ctx.restoreGState()
    }

    /// Draws crisp painted white lane-direction arrows (origin at center, facing UP = -Y)
    private func drawPaintedLaneArrow(ctx: CGContext, token: String, ppm: CGFloat, alpha: CGFloat) {
        let parts = Set(token.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces).lowercased() })
        let hasThrough = parts.isEmpty || parts.contains("through") || parts.contains("none")
        let hasLeft = parts.contains("left") || parts.contains("slight_left") || parts.contains("sharp_left")
        let hasRight = parts.contains("right") || parts.contains("slight_right") || parts.contains("sharp_right")
        let hasReverse = parts.contains("reverse")

        let white = UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: alpha).cgColor
        ctx.saveGState()
        ctx.setFillColor(white)
        ctx.setStrokeColor(white)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)

        let stemW = max(0.9, 0.38 * ppm)
        let shaftTop = -2.2 * ppm
        let shaftBot = 2.4 * ppm
        let headW = 1.08 * ppm
        let headH = 1.35 * ppm

        if hasThrough || (!hasLeft && !hasRight && !hasReverse) {
            ctx.fill(CGRect(x: -stemW * 0.5, y: shaftTop + headH * 0.65, width: stemW, height: shaftBot - (shaftTop + headH * 0.65)))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: shaftTop))
            ctx.addLine(to: CGPoint(x: -headW * 0.65, y: shaftTop + headH))
            ctx.addLine(to: CGPoint(x: headW * 0.65, y: shaftTop + headH))
            ctx.closePath()
            ctx.fillPath()
        }

        if hasLeft {
            ctx.setLineWidth(stemW)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: hasThrough ? 0.55 * ppm : shaftBot))
            ctx.addQuadCurve(to: CGPoint(x: -0.95 * ppm, y: -0.75 * ppm), control: CGPoint(x: -0.15 * ppm, y: -0.25 * ppm))
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: CGPoint(x: -1.42 * ppm, y: -1.12 * ppm))
            ctx.addLine(to: CGPoint(x: -0.50 * ppm, y: -1.18 * ppm))
            ctx.addLine(to: CGPoint(x: -1.06 * ppm, y: -0.22 * ppm))
            ctx.closePath()
            ctx.fillPath()
        }

        if hasRight {
            ctx.setLineWidth(stemW)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: hasThrough ? 0.55 * ppm : shaftBot))
            ctx.addQuadCurve(to: CGPoint(x: 0.95 * ppm, y: -0.75 * ppm), control: CGPoint(x: 0.15 * ppm, y: -0.25 * ppm))
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: CGPoint(x: 1.42 * ppm, y: -1.12 * ppm))
            ctx.addLine(to: CGPoint(x: 0.50 * ppm, y: -1.18 * ppm))
            ctx.addLine(to: CGPoint(x: 1.06 * ppm, y: -0.22 * ppm))
            ctx.closePath()
            ctx.fillPath()
        }

        if hasReverse && !hasLeft {
            ctx.setLineWidth(stemW * 0.85)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0.25 * ppm, y: 1.4 * ppm))
            ctx.addLine(to: CGPoint(x: 0.25 * ppm, y: -0.55 * ppm))
            ctx.addArc(center: CGPoint(x: -0.40 * ppm, y: -0.55 * ppm), radius: 0.65 * ppm, startAngle: 0, endAngle: .pi, clockwise: true)
            ctx.addLine(to: CGPoint(x: -1.05 * ppm, y: 0.65 * ppm))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// Miniature roadside 3D traffic signal & camera icon matching GOFA SuperMap
    private func drawMiniTrafficSignalPole(ctx: CGContext, at pt: CGPoint, ppm: CGFloat, alpha: CGFloat) {
        let s = max(0.9, min(1.5, ppm * 0.22))
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.translateBy(x: pt.x, y: pt.y)

        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.25).cgColor)
        ctx.fillEllipse(in: CGRect(x: -4.2 * s, y: 2.2 * s, width: 8.4 * s, height: 2.4 * s))

        ctx.setStrokeColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(1.5 * s)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 0, y: 3.2 * s))
        ctx.addLine(to: CGPoint(x: 0, y: -4.0 * s))
        ctx.addLine(to: CGPoint(x: -4.0 * s, y: -4.0 * s))
        ctx.strokePath()

        let box = CGRect(x: -6.0 * s, y: -6.6 * s, width: 3.2 * s, height: 5.6 * s)
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.96).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 0.9 * s).cgPath)
        ctx.fillPath()

        let dotR = 0.62 * s
        let cx = box.midX
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.minY + 1.0 * s - dotR, width: dotR * 2, height: dotR * 2))
        ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.midY - dotR, width: dotR * 2, height: dotR * 2))
        ctx.setFillColor(UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.maxY - 1.0 * s - dotR, width: dotR * 2, height: dotR * 2))

        ctx.setFillColor(UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 0.95).cgColor)
        ctx.fill(CGRect(x: -1.8 * s, y: -5.6 * s, width: 3.2 * s, height: 1.4 * s))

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

        // Primary GOFA Emerald button: "Xem đường đi"
        directionsBtn.translatesAutoresizingMaskIntoConstraints = false
        var dirCfg = UIButton.Configuration.filled()
        dirCfg.title = "Xem đường đi"
        dirCfg.baseBackgroundColor = UIColor(red: 0/255, green: 107/255, blue: 62/255, alpha: 1.0)
        dirCfg.baseForegroundColor = .white
        dirCfg.cornerStyle = .capsule
        dirCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 16, weight: .bold)
        directionsBtn.configuration = dirCfg
        directionsBtn.addTarget(self, action: #selector(handleDirections), for: .touchUpInside)

        // Secondary GOFA Black + Champagne-Gold border button: "Dẫn đường bằng Google Maps"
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
