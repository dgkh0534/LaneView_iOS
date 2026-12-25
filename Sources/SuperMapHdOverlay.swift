import UIKit
import MapKit
import CoreLocation

// MARK: - GOFA SuperMap HD Overlay (Thread-Safe Value Snapshot)
/// High-definition lane-level vector road overlay rendered directly on MKMapView.
/// All data is snapshotted as immutable values on the main thread because
/// MKOverlayRenderer.draw(_:zoomScale:in:) executes on background MapKit tile threads.
final class SuperMapHdOverlay: NSObject, MKOverlay {
    let roads: [OsmRoadGeometry]
    let features: [OsmSuperMapFeature]
    let isDarkMode: Bool
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(roads: [OsmRoadGeometry], features: [OsmSuperMapFeature], isDarkMode: Bool) {
        self.roads = roads
        self.features = features
        self.isDarkMode = isDarkMode

        var unionRect = MKMapRect.null
        var refLat: Double = 10.8231
        var hasRefLat = false

        for road in roads {
            for c in road.coordinates {
                if !hasRefLat {
                    refLat = c.latitude
                    hasRefLat = true
                }
                let pt = MKMapPoint(CLLocationCoordinate2D(latitude: c.latitude, longitude: c.longitude))
                let r = MKMapRect(x: pt.x, y: pt.y, width: 0, height: 0)
                unionRect = unionRect.isNull ? r : unionRect.union(r)
            }
        }
        for f in features {
            if !hasRefLat {
                refLat = f.latitude
                hasRefLat = true
            }
            let pt = MKMapPoint(CLLocationCoordinate2D(latitude: f.latitude, longitude: f.longitude))
            let r = MKMapRect(x: pt.x, y: pt.y, width: 0, height: 0)
            unionRect = unionRect.isNull ? r : unionRect.union(r)
        }

        if unionRect.isNull {
            let fallback = CLLocationCoordinate2D(latitude: 10.8231, longitude: 106.6297)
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

// MARK: - GOFA SuperMap HD Renderer
final class SuperMapHdOverlayRenderer: MKOverlayRenderer {
    private let hdOverlay: SuperMapHdOverlay

    private struct PreparedRoad {
        let road: OsmRoadGeometry
        let mapPoints: [MKMapPoint]
        let laneWidthM: CGFloat
        let roadWidthM: CGFloat
        let startIsIntersection: Bool
        let endIsIntersection: Bool
        let refLat: Double
    }

    private struct SnappedFeature {
        let feature: OsmSuperMapFeature
        let roadIndex: Int
        let mapPoint: MKMapPoint
        let segStart: MKMapPoint
        let segEnd: MKMapPoint
        let distFromEndM: Double
        let metersPerMapPt: Double
        let road: OsmRoadGeometry
        let roadWidthM: CGFloat
        let laneWidthM: CGFloat
    }

    private struct NodeKey: Hashable {
        let latQ: Int
        let lonQ: Int
    }

    private let preparedRoads: [PreparedRoad]
    private let snappedFeatures: [SnappedFeature]

    init(overlay: SuperMapHdOverlay) {
        self.hdOverlay = overlay

        // Count endpoint/vertex occurrences to detect real intersections for clean dash trimming
        var nodeCounts: [NodeKey: Int] = [:]
        for road in overlay.roads {
            var seenInWay = Set<NodeKey>()
            for c in road.coordinates {
                let key = NodeKey(latQ: Int((c.latitude * 45000.0).rounded()), lonQ: Int((c.longitude * 45000.0).rounded()))
                if seenInWay.insert(key).inserted {
                    nodeCounts[key, default: 0] += 1
                }
            }
        }

        var prep: [PreparedRoad] = []
        prep.reserveCapacity(overlay.roads.count)
        for road in overlay.roads {
            guard road.coordinates.count >= 2 else { continue }
            let pts = road.coordinates.map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)) }
            let laneW: CGFloat = road.isMajor ? 3.10 : 2.85
            let roadW: CGFloat = max(4.8, CGFloat(max(1, road.lanes)) * laneW)
            let firstC = road.coordinates[0]
            let lastC = road.coordinates[road.coordinates.count - 1]
            let kStart = NodeKey(latQ: Int((firstC.latitude * 45000.0).rounded()), lonQ: Int((firstC.longitude * 45000.0).rounded()))
            let kEnd = NodeKey(latQ: Int((lastC.latitude * 45000.0).rounded()), lonQ: Int((lastC.longitude * 45000.0).rounded()))
            prep.append(PreparedRoad(
                road: road,
                mapPoints: pts,
                laneWidthM: laneW,
                roadWidthM: roadW,
                startIsIntersection: (nodeCounts[kStart] ?? 0) >= 2,
                endIsIntersection: (nodeCounts[kEnd] ?? 0) >= 2,
                refLat: firstC.latitude
            ))
        }
        self.preparedRoads = prep

        // Pre-snap crossings & traffic signals to nearest ground road segment within 20m
        var snapped: [SnappedFeature] = []
        var placedCrossingPoints: [MKMapPoint] = []
        for f in overlay.features {
            let fMp = MKMapPoint(CLLocationCoordinate2D(latitude: f.latitude, longitude: f.longitude))
            let mPerMapPt = max(1e-6, 1.0 / MKMapPointsPerMeterAtLatitude(f.latitude))
            var bestDistM = 20.0
            var bestResult: SnappedFeature? = nil

            for (rIdx, pr) in prep.enumerated() {
                if pr.road.isTunnel || pr.road.layer < 0 { continue }
                guard pr.mapPoints.count >= 2 else { continue }
                var totalRemainingM = 0.0
                var segLengthsM: [Double] = []
                segLengthsM.reserveCapacity(pr.mapPoints.count - 1)
                for i in 0..<(pr.mapPoints.count - 1) {
                    let dx = pr.mapPoints[i + 1].x - pr.mapPoints[i].x
                    let dy = pr.mapPoints[i + 1].y - pr.mapPoints[i].y
                    let l = hypot(dx, dy) * mPerMapPt
                    segLengthsM.append(l)
                    totalRemainingM += l
                }
                var walkedM = 0.0
                for i in 0..<(pr.mapPoints.count - 1) {
                    let a = pr.mapPoints[i]
                    let b = pr.mapPoints[i + 1]
                    let dx = b.x - a.x
                    let dy = b.y - a.y
                    let len2 = dx * dx + dy * dy
                    if len2 < 1e-6 {
                        walkedM += segLengthsM[i]
                        continue
                    }
                    let t = max(0.0, min(1.0, ((fMp.x - a.x) * dx + (fMp.y - a.y) * dy) / len2))
                    let px = a.x + t * dx
                    let py = a.y + t * dy
                    let distM = hypot(fMp.x - px, fMp.y - py) * mPerMapPt
                    if distM < bestDistM {
                        bestDistM = distM
                        let distEnd = max(0.0, totalRemainingM - (walkedM + t * segLengthsM[i]))
                        bestResult = SnappedFeature(
                            feature: f,
                            roadIndex: rIdx,
                            mapPoint: MKMapPoint(x: px, y: py),
                            segStart: a,
                            segEnd: b,
                            distFromEndM: distEnd,
                            metersPerMapPt: mPerMapPt,
                            road: pr.road,
                            roadWidthM: pr.roadWidthM,
                            laneWidthM: pr.laneWidthM
                        )
                    }
                    walkedM += segLengthsM[i]
                }
            }

            if let hit = bestResult {
                // Deduplicate overlapping crosswalks within 13m (signals still draw even near a crosswalk)
                if hit.feature.kind == .crossing {
                    let tooClose = placedCrossingPoints.contains { other in
                        hypot(hit.mapPoint.x - other.x, hit.mapPoint.y - other.y) * hit.metersPerMapPt < 13.0
                    }
                    if tooClose { continue }
                    placedCrossingPoints.append(hit.mapPoint)
                }
                snapped.append(hit)
            }
        }
        self.snappedFeatures = snapped

        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard !preparedRoads.isEmpty else { return }

        // Compute exact renderer points-per-meter at overlay reference latitude
        let refCoord = hdOverlay.coordinate
        let mpA = MKMapPoint(refCoord)
        let mpB = MKMapPoint(CLLocationCoordinate2D(latitude: refCoord.latitude + 0.0001, longitude: refCoord.longitude))
        let ptA = point(for: mpA)
        let ptB = point(for: mpB)
        let ptsPerMeter = CGFloat(hypot(ptB.x - ptA.x, ptB.y - ptA.y) / 11.132)
        guard ptsPerMeter > 0.0001 else { return }
        let screenPtsPerMeter = ptsPerMeter * zoomScale
        guard screenPtsPerMeter >= 1.05 else { return }

        let isDark = hdOverlay.isDarkMode
        let hdAlpha = min(1.0, max(0.0, (screenPtsPerMeter - 1.05) / 1.10))

        // Static RGB palette (strictly thread-safe, harmonizes with Apple Maps light & dark modes)
        let curbColor = isDark
            ? UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.40).cgColor
            : UIColor(red: 100/255, green: 116/255, blue: 139/255, alpha: 0.32).cgColor
        let edgeWhite = isDark
            ? UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 0.72).cgColor
            : UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.94).cgColor
        let asphaltColor = isDark
            ? UIColor(red: 49/255, green: 63/255, blue: 84/255, alpha: 1.0).cgColor
            : UIColor(red: 141/255, green: 149/255, blue: 163/255, alpha: 1.0).cgColor
        let laneWhite = UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.88 * hdAlpha).cgColor
        let centerYellow = UIColor(red: 234/255, green: 179/255, blue: 8/255, alpha: 0.88 * hdAlpha).cgColor
        let bridgeShadowColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: isDark ? 0.28 : 0.20).cgColor

        // Partition roads by grade separation
        var tunnels: [PreparedRoad] = []
        var ground: [PreparedRoad] = []
        var bridges: [PreparedRoad] = []
        for pr in preparedRoads {
            if pr.road.isTunnel || pr.road.layer < 0 {
                tunnels.append(pr)
            } else if pr.road.isBridge || pr.road.layer > 0 {
                bridges.append(pr)
            } else {
                ground.append(pr)
            }
        }

        // Convert MKMapPoints into CGPoints once per tile draw
        func toCG(_ mps: [MKMapPoint]) -> [CGPoint] {
            mps.map { point(for: $0) }
        }

        func strokeRoadList(_ list: [(PreparedRoad, [CGPoint])], widthDeltaM: CGFloat, color: CGColor, cap: CGLineCap) {
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineCap(cap)
            ctx.setLineJoin(.round)
            for (pr, pts) in list where pts.count >= 2 {
                ctx.setLineWidth(max(1.0, (pr.roadWidthM + widthDeltaM) * ptsPerMeter))
                ctx.beginPath()
                ctx.move(to: pts[0])
                for i in 1..<pts.count {
                    ctx.addLine(to: pts[i])
                }
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        func drawInternalMarkings(for list: [(PreparedRoad, [CGPoint])]) {
            guard hdAlpha > 0.05 else { return }
            let trimPts = 6.5 * ptsPerMeter
            let dashW = max(0.7, 0.24 * ptsPerMeter)
            ctx.saveGState()
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(dashW)

            for (pr, rawPts) in list where rawPts.count >= 2 {
                let pts = trimPolylineEnds(
                    rawPts,
                    trimStart: pr.startIsIntersection ? trimPts : 0,
                    trimEnd: pr.endIsIntersection ? trimPts : 0
                )
                guard pts.count >= 2 else { continue }
                let lanes = max(1, pr.road.lanes)

                if pr.road.isOneWay && lanes >= 2 {
                    ctx.setStrokeColor(laneWhite)
                    ctx.setLineDash(phase: 0, lengths: [3.4 * ptsPerMeter, 4.8 * ptsPerMeter])
                    for k in 1..<lanes {
                        let offPts = (-CGFloat(lanes) * 0.5 + CGFloat(k)) * pr.laneWidthM * ptsPerMeter
                        let offPath = offsetPoints(pts, by: offPts)
                        strokePolyline(offPath, in: ctx)
                    }
                } else if !pr.road.isOneWay {
                    if lanes <= 2 {
                        ctx.setStrokeColor(centerYellow)
                        ctx.setLineDash(phase: 0, lengths: [3.2 * ptsPerMeter, 4.6 * ptsPerMeter])
                        strokePolyline(pts, in: ctx)
                    } else {
                        // Solid double-yellow median on wide two-way boulevards + white dashed half-lanes
                        ctx.setStrokeColor(centerYellow)
                        ctx.setLineDash(phase: 0, lengths: [])
                        let sep = max(0.5, 0.28 * ptsPerMeter)
                        strokePolyline(offsetPoints(pts, by: -sep), in: ctx)
                        strokePolyline(offsetPoints(pts, by: sep), in: ctx)

                        let halfLanes = max(1, lanes / 2)
                        if halfLanes >= 2 {
                            ctx.setStrokeColor(laneWhite)
                            ctx.setLineDash(phase: 0, lengths: [3.4 * ptsPerMeter, 4.8 * ptsPerMeter])
                            for k in 1..<halfLanes {
                                let d = CGFloat(k) * pr.laneWidthM * ptsPerMeter
                                strokePolyline(offsetPoints(pts, by: d), in: ctx)
                                strokePolyline(offsetPoints(pts, by: -d), in: ctx)
                            }
                        }
                    }
                }
            }
            ctx.restoreGState()
        }

        // 1. Tunnels (dashed purple-indigo underpass corridor)
        if !tunnels.isEmpty {
            let tunnelPairs = tunnels.map { ($0, toCG($0.mapPoints)) }
            strokeRoadList(tunnelPairs, widthDeltaM: 0.4, color: UIColor(red: 124/255, green: 58/255, blue: 237/255, alpha: 0.22).cgColor, cap: .round)
            ctx.saveGState()
            ctx.setStrokeColor(UIColor(red: 139/255, green: 92/255, blue: 246/255, alpha: 0.72).cgColor)
            ctx.setLineDash(phase: 0, lengths: [4.2 * ptsPerMeter, 3.6 * ptsPerMeter])
            ctx.setLineCap(.butt)
            for (pr, pts) in tunnelPairs where pts.count >= 2 {
                ctx.setLineWidth(max(1.2, 0.45 * ptsPerMeter))
                strokePolyline(pts, in: ctx)
            }
            ctx.restoreGState()
        }

        // 2. Ground Roads — Clean Flat-Capped Seamless Cartography (ZERO black sausage end-caps!)
        let groundPairs = ground.map { ($0, toCG($0.mapPoints)) }
        strokeRoadList(groundPairs, widthDeltaM: 0.28, color: curbColor, cap: .butt)
        strokeRoadList(groundPairs, widthDeltaM: 0.16, color: edgeWhite, cap: .butt)
        strokeRoadList(groundPairs, widthDeltaM: -0.34, color: asphaltColor, cap: .butt)

        // 3. Internal White Dashed / Yellow Centerlines
        drawInternalMarkings(for: groundPairs)

        // 4. Zebra Crosswalks + Solid White Stop Lines + Mini 3D Traffic Signal Poles
        var drawnCrosswalkCenters: [CGPoint] = []
        var signalAnchorsByRoad: [Int: [SnappedFeature]] = [:]
        if screenPtsPerMeter >= 1.25 {
            for sf in snappedFeatures {
                signalAnchorsByRoad[sf.roadIndex, default: []].append(sf)
                let p = point(for: sf.mapPoint)
                let a = point(for: sf.segStart)
                let b = point(for: sf.segEnd)
                let dx = b.x - a.x
                let dy = b.y - a.y
                let len = hypot(dx, dy)
                guard len > 0.001 else { continue }
                let tx = dx / len
                let ty = dy / len
                let rx = -ty
                let ry = tx
                let angle = atan2(ty, tx)
                let roadW = sf.roadWidthM * ptsPerMeter

                // Asphalt backing patch so dashed lane dividers do not cut through the zebra bars
                ctx.saveGState()
                ctx.translateBy(x: p.x, y: p.y)
                ctx.rotate(by: angle)
                ctx.setFillColor(asphaltColor)
                let patchLen = 5.0 * ptsPerMeter
                let patchW = max(2.0, (sf.roadWidthM - 0.55) * ptsPerMeter)
                ctx.fill(CGRect(x: -patchLen * 0.5, y: -patchW * 0.5, width: patchLen, height: patchW))

                // Crisp white Zebra Crosswalk bars spanning carriageway width
                let usableW = max(1.6, (sf.roadWidthM - 1.1) * ptsPerMeter)
                let barLen = 3.8 * ptsPerMeter
                let barW = max(0.8, 0.48 * ptsPerMeter)
                let step = 0.92 * ptsPerMeter
                let barCount = max(3, Int((usableW / max(0.5, step)).rounded()))
                let actualSpan = CGFloat(barCount - 1) * step
                ctx.setFillColor(UIColor(red: 255/255, green: 255/255, blue: 255/255, alpha: 0.94 * hdAlpha).cgColor)
                for i in 0..<barCount {
                    let yOff = -actualSpan * 0.5 + CGFloat(i) * step
                    ctx.fill(CGRect(x: -barLen * 0.5, y: yOff - barW * 0.5, width: barLen, height: barW))
                }

                // Crisp solid white Stop Line upstream of crosswalk
                let stopThick = max(0.9, 0.52 * ptsPerMeter)
                let stopX = -3.1 * ptsPerMeter
                if sf.road.isOneWay {
                    ctx.fill(CGRect(x: stopX - stopThick * 0.5, y: -patchW * 0.48, width: stopThick, height: patchW * 0.96))
                } else {
                    // Two-way road: stop bar on the right-hand approach half
                    ctx.fill(CGRect(x: stopX - stopThick * 0.5, y: 0.05 * ptsPerMeter, width: stopThick, height: patchW * 0.46))
                }
                ctx.restoreGState()

                drawnCrosswalkCenters.append(p)

                // Miniature 3D-style roadside traffic signal & camera pole (GOFA screenshot 2!)
                if sf.feature.kind == .trafficSignal {
                    let poleX = p.x - tx * (2.8 * ptsPerMeter) + rx * ((sf.roadWidthM * 0.5 + 2.4) * ptsPerMeter)
                    let poleY = p.y - ty * (2.8 * ptsPerMeter) + ry * ((sf.roadWidthM * 0.5 + 2.4) * ptsPerMeter)
                    drawMiniTrafficSignalPole(ctx: ctx, at: CGPoint(x: poleX, y: poleY), ppm: ptsPerMeter, alpha: hdAlpha)
                }
            }
        }

        // 5. Painted White Lane Direction Arrows (`turn:lanes` or default approach arrows before crossings/signals)
        if screenPtsPerMeter >= 1.50 {
            for (rIdx, pr) in preparedRoads.enumerated() {
                if pr.road.isTunnel || pr.road.layer < 0 { continue }
                let lanes = max(1, pr.road.lanes)
                guard lanes >= 2 else { continue }
                let hasExplicitTurns = !pr.road.turnLanes.isEmpty
                let anchors = signalAnchorsByRoad[rIdx] ?? []
                guard hasExplicitTurns || (pr.road.isOneWay && pr.road.isMajor && !anchors.isEmpty) else { continue }

                let cgPts = toCG(pr.mapPoints)
                guard cgPts.count >= 2 else { continue }
                let totalLenPts = polylineLength(cgPts)
                guard totalLenPts >= 18.0 * ptsPerMeter else { continue }

                let tokens = resolveArrowTokens(explicit: pr.road.turnLanes, lanes: lanes)
                var targetDistancesPts: [CGFloat] = []

                if let nearestAnchor = anchors.sorted(by: { $0.distFromEndM < $1.distFromEndM }).first {
                    let anchorDistFromEndPts = CGFloat(nearestAnchor.distFromEndM) * ptsPerMeter
                    let arrowDistFromEndPts = anchorDistFromEndPts + 15.0 * ptsPerMeter
                    if arrowDistFromEndPts < totalLenPts - 6.0 * ptsPerMeter {
                        targetDistancesPts.append(totalLenPts - arrowDistFromEndPts)
                    }
                } else if hasExplicitTurns {
                    let arrowDistFromStart = max(8.0 * ptsPerMeter, totalLenPts - 16.0 * ptsPerMeter)
                    targetDistancesPts.append(arrowDistFromStart)
                }

                for distAlong in targetDistancesPts {
                    guard let sample = samplePolyline(cgPts, atDistance: distAlong) else { continue }
                    let tooCloseToCrossing = drawnCrosswalkCenters.contains {
                        hypot($0.x - sample.point.x, $0.y - sample.point.y) < 9.0 * ptsPerMeter
                    }
                    if tooCloseToCrossing { continue }

                    let tx = sample.tangent.x
                    let ty = sample.tangent.y
                    let rx = -ty
                    let ry = tx
                    let headingRad = atan2(tx, -ty)

                    for k in 0..<lanes {
                        let token = tokens[min(k, tokens.count - 1)]
                        let offPts = (-CGFloat(lanes) * 0.5 + CGFloat(k) + 0.5) * pr.laneWidthM * ptsPerMeter
                        let cx = sample.point.x + rx * offPts
                        let cy = sample.point.y + ry * offPts
                        ctx.saveGState()
                        ctx.translateBy(x: cx, y: cy)
                        ctx.rotate(by: headingRad)
                        drawPaintedLaneArrow(ctx: ctx, token: token, ppm: ptsPerMeter, alpha: 0.94 * hdAlpha)
                        ctx.restoreGState()
                    }
                }
            }
        }

        // 6. Bridges / Overpasses painted strictly ABOVE ground roads (flat butt caps — seamless ramps!)
        if !bridges.isEmpty {
            let bridgePairs = bridges.map { ($0, toCG($0.mapPoints)) }
            strokeRoadList(bridgePairs, widthDeltaM: 1.15, color: bridgeShadowColor, cap: .butt)
            strokeRoadList(bridgePairs, widthDeltaM: 0.28, color: curbColor, cap: .butt)
            strokeRoadList(bridgePairs, widthDeltaM: 0.16, color: edgeWhite, cap: .butt)
            strokeRoadList(bridgePairs, widthDeltaM: -0.34, color: asphaltColor, cap: .butt)
            drawInternalMarkings(for: bridgePairs)
        }
    }

    private func resolveArrowTokens(explicit: [String], lanes: Int) -> [String] {
        if !explicit.isEmpty {
            return explicit
        }
        switch lanes {
        case 2: return ["left;through", "through;right"]
        case 3: return ["left;through", "through;right", "through;right"]
        default: return ["left;through", "through", "through", "through;right"]
        }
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

        // Subtle pole shadow
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.25).cgColor)
        ctx.fillEllipse(in: CGRect(x: -4.2 * s, y: 2.2 * s, width: 8.4 * s, height: 2.4 * s))

        // Vertical pole + short arm
        ctx.setStrokeColor(UIColor(red: 51/255, green: 65/255, blue: 85/255, alpha: 0.95).cgColor)
        ctx.setLineWidth(1.5 * s)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 0, y: 3.2 * s))
        ctx.addLine(to: CGPoint(x: 0, y: -4.0 * s))
        ctx.addLine(to: CGPoint(x: -4.0 * s, y: -4.0 * s))
        ctx.strokePath()

        // Signal box housing
        let box = CGRect(x: -6.0 * s, y: -6.6 * s, width: 3.2 * s, height: 5.6 * s)
        ctx.setFillColor(UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.96).cgColor)
        ctx.addPath(UIBezierPath(roundedRect: box, cornerRadius: 0.9 * s).cgPath)
        ctx.fillPath()

        // Red / Yellow / Green LEDs
        let dotR = 0.62 * s
        let cx = box.midX
        ctx.setFillColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.minY + 1.0 * s - dotR, width: dotR * 2, height: dotR * 2))
        ctx.setFillColor(UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.midY - dotR, width: dotR * 2, height: dotR * 2))
        ctx.setFillColor(UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - dotR, y: box.maxY - 1.0 * s - dotR, width: dotR * 2, height: dotR * 2))

        // Tiny amber/black camera cap above arm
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

    private func polylineLength(_ pts: [CGPoint]) -> CGFloat {
        var total: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            total += hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
        }
        return total
    }

    private func samplePolyline(_ pts: [CGPoint], atDistance target: CGFloat) -> (point: CGPoint, tangent: CGPoint)? {
        guard pts.count >= 2 else { return nil }
        var walked: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            let a = pts[i]
            let b = pts[i + 1]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let segLen = hypot(dx, dy)
            if segLen < 1e-4 { continue }
            if walked + segLen >= target {
                let t = max(0, min(1, (target - walked) / segLen))
                return (CGPoint(x: a.x + dx * t, y: a.y + dy * t), CGPoint(x: dx / segLen, y: dy / segLen))
            }
            walked += segLen
        }
        return nil
    }

    private func trimPolylineEnds(_ pts: [CGPoint], trimStart: CGFloat, trimEnd: CGFloat) -> [CGPoint] {
        guard pts.count >= 2 else { return pts }
        let total = polylineLength(pts)
        guard total > trimStart + trimEnd + 4.0 else { return [] }
        let startD = max(0, trimStart)
        let endD = max(startD + 1.0, total - trimEnd)

        var out: [CGPoint] = []
        if let sp = samplePolyline(pts, atDistance: startD) {
            out.append(sp.point)
        }
        var walked: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            let segLen = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            walked += segLen
            if walked > startD && walked < endD {
                out.append(pts[i + 1])
            }
        }
        if let ep = samplePolyline(pts, atDistance: endD) {
            out.append(ep.point)
        }
        return out
    }

    private func offsetPoints(_ pts: [CGPoint], by offset: CGFloat) -> [CGPoint] {
        guard pts.count >= 2, abs(offset) > 0.01 else { return pts }
        var out: [CGPoint] = []
        out.reserveCapacity(pts.count)

        for i in 0..<pts.count {
            var nx: CGFloat = 0
            var ny: CGFloat = 0
            if i > 0 {
                let dx = pts[i].x - pts[i - 1].x
                let dy = pts[i].y - pts[i - 1].y
                let l = max(1e-4, hypot(dx, dy))
                nx += -dy / l
                ny += dx / l
            }
            if i < pts.count - 1 {
                let dx = pts[i + 1].x - pts[i].x
                let dy = pts[i + 1].y - pts[i].y
                let l = max(1e-4, hypot(dx, dy))
                nx += -dy / l
                ny += dx / l
            }
            let nl = max(1e-4, hypot(nx, ny))
            out.append(CGPoint(x: pts[i].x + (nx / nl) * offset, y: pts[i].y + (ny / nl) * offset))
        }
        return out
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
