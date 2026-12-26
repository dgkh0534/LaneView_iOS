import Foundation
import CoreLocation

// MARK: - Slippy Map Tile Key (Zoom 15 Spatial Grid)
struct SlippyTileKey: Hashable, Codable {
    let z: Int
    let x: Int
    let y: Int

    var tileKey: String { "\(z)/\(x)/\(y)" }
    var fileName: String { "\(z)_\(x)_\(y).json" }

    static func tileKey(for coord: CLLocationCoordinate2D, zoom: Int = 15) -> SlippyTileKey {
        let clampedLat = max(-85.0511, min(85.0511, coord.latitude))
        let n = pow(2.0, Double(zoom))
        let x = Int(floor((coord.longitude + 180.0) / 360.0 * n))
        let latRad = clampedLat * .pi / 180.0
        let y = Int(floor((1.0 - asinh(tan(latRad)) / .pi) / 2.0 * n))
        let maxIdx = Int(n) - 1
        return SlippyTileKey(
            z: zoom,
            x: max(0, min(maxIdx, x)),
            y: max(0, min(maxIdx, y))
        )
    }

    static func tileKeysCovering(south: Double, west: Double, north: Double, east: Double, zoom: Int = 15) -> [SlippyTileKey] {
        let nw = tileKey(for: CLLocationCoordinate2D(latitude: north, longitude: west), zoom: zoom)
        let se = tileKey(for: CLLocationCoordinate2D(latitude: south, longitude: east), zoom: zoom)
        let minX = min(nw.x, se.x)
        let maxX = max(nw.x, se.x)
        let minY = min(nw.y, se.y)
        let maxY = max(nw.y, se.y)
        var keys: [SlippyTileKey] = []
        // Safety cap: max 3x3 Z15 tiles (~3.6km x 3.6km)
        for x in minX...min(maxX, minX + 2) {
            for y in minY...min(maxY, minY + 2) {
                keys.append(SlippyTileKey(z: zoom, x: x, y: y))
            }
        }
        return keys
    }

    static func unionBoundingBox(for keys: [SlippyTileKey], padDeg: Double = 0.0010) -> (south: Double, west: Double, north: Double, east: Double)? {
        guard let first = keys.first else { return nil }
        var b = first.boundingBox()
        for k in keys.dropFirst() {
            let kb = k.boundingBox()
            if kb.south < b.south { b.south = kb.south }
            if kb.west < b.west { b.west = kb.west }
            if kb.north > b.north { b.north = kb.north }
            if kb.east > b.east { b.east = kb.east }
        }
        return (
            south: b.south - padDeg,
            west: b.west - padDeg,
            north: b.north + padDeg,
            east: b.east + padDeg
        )
    }

    func boundingBox() -> (south: Double, west: Double, north: Double, east: Double) {
        let n = pow(2.0, Double(z))
        let west = Double(x) / n * 360.0 - 180.0
        let east = Double(x + 1) / n * 360.0 - 180.0
        let northRad = atan(sinh(.pi * (1.0 - 2.0 * Double(y) / n)))
        let southRad = atan(sinh(.pi * (1.0 - 2.0 * Double(y + 1) / n)))
        return (
            south: southRad * 180.0 / .pi,
            west: west,
            north: northRad * 180.0 / .pi,
            east: east
        )
    }
}

// MARK: - Precomputed HD Lane Geometry Models (Immutable & Codable)
enum LaneDividerKind: String, Codable {
    case centerDoubleYellow = "center_double_yellow"
    case dashedYellow = "center_dashed_yellow"
    case dashedWhite = "lane_dashed_white"
    case edgeSolidWhite = "edge_solid_white"
    case tunnelCenterDashed = "tunnel_center_dashed"
}

struct PrecomputedRoadSurface: Codable, Equatable {
    let roadId: Int64
    let coordinates: [OsmCoord]
    let widthM: Double
    let endWidthM: Double
    /// Convex 4-vertex quad strips `[L_i, L_{i+1}, R_{i+1}, R_i, ...]` for smooth self-intersection-free 20m taper
    let taperPolygonCoords: [OsmCoord]
    let taperCasingQuadCoords: [OsmCoord]
    let lanes: Int
    let isOneWay: Bool
    let isMajor: Bool
    let layer: Int
    let isBridge: Bool
    let isTunnel: Bool
    /// True when endpoint connects directly to a ground road or another segment (controls flat butt vs welded round join)
    let flatStartCap: Bool
    let flatEndCap: Bool
    let name: String
}

struct PrecomputedLaneDivider: Codable, Equatable {
    let roadId: Int64
    let coordinates: [OsmCoord]
    let kind: LaneDividerKind
    let layer: Int
    let isBridge: Bool
    let isTunnel: Bool
}

struct PrecomputedLaneArrow: Codable, Equatable {
    let roadId: Int64
    let coordinate: OsmCoord
    /// Clockwise compass heading in degrees (0 = North, 90 = East)
    let headingDeg: Double
    let token: String
    let laneIndex: Int
    let layer: Int
    let isBridge: Bool
}

struct PrecomputedLaneCenterline: Codable, Equatable {
    let roadId: Int64
    let laneIndex: Int
    let totalLanes: Int
    let turnPermissions: [String]
    let coordinates: [OsmCoord]
    let bearingDeg: Double
    let layer: Int
    let isBridge: Bool
    let isTunnel: Bool
}

struct PrecomputedCrosswalk: Codable, Equatable {
    let id: Int64
    let coordinate: OsmCoord
    let tangentDeg: Double
    let roadWidthM: Double
    let isOneWay: Bool
    let isTrafficSignal: Bool
    let layer: Int
    let isBridge: Bool
}

struct PrecomputedRoadLabel: Codable, Equatable {
    let roadId: Int64
    let text: String
    let coordinate: OsmCoord
    let tangentDeg: Double
    let layer: Int
    let isBridge: Bool
    let isMajor: Bool
}

struct PrecomputedHdTile: Codable {
    let tileKey: String
    let updatedAt: Date
    let isCompleteTile: Bool
    let roadSurfaces: [PrecomputedRoadSurface]
    let laneDividers: [PrecomputedLaneDivider]
    let laneArrows: [PrecomputedLaneArrow]
    let laneCenterlines: [PrecomputedLaneCenterline]
    let crosswalks: [PrecomputedCrosswalk]
    let roadLabels: [PrecomputedRoadLabel]
}

struct LaneSnapResult: Equatable {
    let snappedCoordinate: CLLocationCoordinate2D
    let laneIndex: Int
    let totalLanes: Int
    let turnPermissions: [String]
    let laneBearingDeg: Double
    let lateralDistanceM: Double

    static func == (lhs: LaneSnapResult, rhs: LaneSnapResult) -> Bool {
        lhs.laneIndex == rhs.laneIndex &&
        lhs.totalLanes == rhs.totalLanes &&
        lhs.turnPermissions == rhs.turnPermissions &&
        abs(lhs.snappedCoordinate.latitude - rhs.snappedCoordinate.latitude) < 1e-7 &&
        abs(lhs.snappedCoordinate.longitude - rhs.snappedCoordinate.longitude) < 1e-7
    }
}

// MARK: - OSM-to-HD-Lane Engine & Slippy Z15 Tile Cache Manager (v3.4.1 — 60 FPS)
/// Builds, caches (RAM NSCache + Disk JSON), and serves complete Slippy Map Z15 tiles.
/// All offset geometry, convex 20m taper quads, junction welding, and automatic `turn:lanes`
/// inference run asynchronously off the Main Thread (`Task.detached`).
final class LaneTileCacheManager {

    static let shared = LaneTileCacheManager()
    static let majorLaneWidthM: Double = 3.65
    static let standardLaneWidthM: Double = 3.45
    static let singleAlleyWidthM: Double = 4.60
    static let outerCurbMarginM: Double = 0.30
    static let taperLengthM: Double = 20.0

    private final class CachedTileBox: NSObject {
        let tile: PrecomputedHdTile
        init(_ tile: PrecomputedHdTile) {
            self.tile = tile
        }
    }

    private struct NodeGridKey: Hashable {
        let latQ: Int
        let lonQ: Int
    }

    private struct OutgoingEdge {
        let way: OsmRoadGeometry
        let outgoingBearingDeg: Double
    }

    private let memoryCache = NSCache<NSString, CachedTileBox>()
    private let diskQueue = DispatchQueue(label: "vn.laneview.hd.tilecache.v2", qos: .utility)
    private let diskDirURL: URL?
    private let tileTtlSeconds: TimeInterval = 7 * 24 * 3600

    private init() {
        memoryCache.countLimit = 72
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            // v2 directory invalidates any partial 450m tiles from earlier builds
            let dir = caches.appendingPathComponent("laneview_hd_tiles_z15_v2", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            diskDirURL = dir
        } else {
            diskDirURL = nil
        }
    }

    // MARK: - Public Cache Retrieval (Only serves 100% Complete Full-BBox Z15 Tiles)
    func cachedTile(for key: SlippyTileKey) -> PrecomputedHdTile? {
        let nsKey = key.tileKey as NSString
        if let box = memoryCache.object(forKey: nsKey), box.tile.isCompleteTile {
            return box.tile
        }
        guard let dir = diskDirURL else { return nil }
        let fileURL = dir.appendingPathComponent(key.fileName)
        guard let data = try? Data(contentsOf: fileURL),
              let tile = try? JSONDecoder().decode(PrecomputedHdTile.self, from: data) else {
            return nil
        }
        if !tile.isCompleteTile || Date().timeIntervalSince(tile.updatedAt) > tileTtlSeconds {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        memoryCache.setObject(CachedTileBox(tile), forKey: nsKey)
        return tile
    }

    func cachedTiles(coveringSouth south: Double, west: Double, north: Double, east: Double) -> [PrecomputedHdTile] {
        let keys = SlippyTileKey.tileKeysCovering(south: south, west: west, north: north, east: east, zoom: 15)
        var out: [PrecomputedHdTile] = []
        out.reserveCapacity(keys.count)
        for key in keys {
            if let hit = cachedTile(for: key) {
                out.append(hit)
            }
        }
        return out
    }

    func cachedTiles(around center: CLLocationCoordinate2D, radiusDeg: Double = 0.0045) -> [PrecomputedHdTile] {
        cachedTiles(
            coveringSouth: center.latitude - radiusDeg,
            west: center.longitude - radiusDeg,
            north: center.latitude + radiusDeg,
            east: center.longitude + radiusDeg
        )
    }

    // MARK: - Async Background OSM-to-HD-Lane Pipeline
    /// Compiles OSM ways into precomputed Slippy Z15 tiles on a detached background task.
    /// Only tiles listed in `completeTileKeys` (whose full Z15 bounding box was fetched) are persisted to cache,
    /// guaranteeing ZERO truncated mid-screen roads!
    func buildAndCacheTilesAsync(
        roads: [OsmRoadGeometry],
        features: [OsmSuperMapFeature],
        center: CLLocationCoordinate2D,
        completeTileKeys: [SlippyTileKey] = [],
        onReady: (([PrecomputedHdTile]) -> Void)? = nil
    ) {
        guard !roads.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }

            let centerKey = SlippyTileKey.tileKey(for: center, zoom: 15)
            let completeSet = Set(completeTileKeys)
            let targetKeys: [SlippyTileKey]
            if !completeTileKeys.isEmpty {
                targetKeys = completeTileKeys
            } else {
                targetKeys = [centerKey]
            }

            let masterTile = self.compileHdTile(
                tileKey: centerKey.tileKey,
                roads: roads,
                features: features,
                isCompleteTile: completeSet.contains(centerKey)
            )

            var builtTiles: [PrecomputedHdTile] = []
            builtTiles.reserveCapacity(targetKeys.count)

            for key in targetKeys {
                let bbox = key.boundingBox()
                let pad = 0.0010
                let s = bbox.south - pad
                let n = bbox.north + pad
                let w = bbox.west - pad
                let e = bbox.east + pad

                let subSurfaces = masterTile.roadSurfaces.filter { self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e) }
                if subSurfaces.isEmpty && key != centerKey { continue }
                let subRoadIds = Set(subSurfaces.map { $0.roadId })
                let subDividers = masterTile.laneDividers.filter { subRoadIds.contains($0.roadId) }
                let subArrows = masterTile.laneArrows.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subCenterlines = masterTile.laneCenterlines.filter { subRoadIds.contains($0.roadId) || subRoadIds.contains(-$0.roadId) }
                let subCrosswalks = masterTile.crosswalks.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subLabels = masterTile.roadLabels.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }

                let isComplete = completeSet.contains(key)
                let tile = PrecomputedHdTile(
                    tileKey: key.tileKey,
                    updatedAt: Date(),
                    isCompleteTile: isComplete,
                    roadSurfaces: subSurfaces,
                    laneDividers: subDividers,
                    laneArrows: subArrows,
                    laneCenterlines: subCenterlines,
                    crosswalks: subCrosswalks,
                    roadLabels: subLabels
                )
                if isComplete {
                    self.store(tile: tile, for: key)
                }
                builtTiles.append(tile)
            }

            let finalTiles = builtTiles.isEmpty ? [masterTile] : builtTiles
            if let onReady = onReady {
                await MainActor.run {
                    onReady(finalTiles)
                }
            }
        }
    }

    private func store(tile: PrecomputedHdTile, for key: SlippyTileKey) {
        guard tile.isCompleteTile else { return }
        memoryCache.setObject(CachedTileBox(tile), forKey: key.tileKey as NSString)
        guard let dir = diskDirURL else { return }
        let fileURL = dir.appendingPathComponent(key.fileName)
        diskQueue.async { [weak self] in
            if let data = try? JSONEncoder().encode(tile) {
                try? data.write(to: fileURL, options: .atomic)
            }
            self?.pruneDiskCacheIfNeeded(in: dir, maxFiles: 80)
        }
    }

    private func pruneDiskCacheIfNeeded(in dir: URL, maxFiles: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), files.count > maxFiles else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for stale in sorted.dropFirst(maxFiles) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    // MARK: - Snap-to-Lane (Real-Time GPS Centerline Lock <= 2.5m & < 25 deg)
    func snapToNearestLane(
        coordinate: CLLocationCoordinate2D,
        courseDeg: Double,
        maxRadiusM: Double = 2.5,
        maxHeadingDeltaDeg: Double = 25.0
    ) -> LaneSnapResult? {
        let key = SlippyTileKey.tileKey(for: coordinate, zoom: 15)
        let tile = cachedTile(for: key) ?? TelemetryStore.shared.snapshot.hdTiles.first(where: { $0.tileKey == key.tileKey }) ?? TelemetryStore.shared.snapshot.hdTiles.first
        guard let activeTile = tile, !activeTile.laneCenterlines.isEmpty else {
            return nil
        }

        let cosLat = max(0.2, cos(coordinate.latitude * .pi / 180.0))
        var bestResult: LaneSnapResult? = nil
        var bestDistM = maxRadiusM

        for lane in activeTile.laneCenterlines where lane.coordinates.count >= 2 && !lane.isTunnel {
            for i in 0..<(lane.coordinates.count - 1) {
                let a = lane.coordinates[i]
                let b = lane.coordinates[i + 1]
                let ax = (a.longitude - coordinate.longitude) * 111320.0 * cosLat
                let ay = (a.latitude - coordinate.latitude) * 111320.0
                let bx = (b.longitude - coordinate.longitude) * 111320.0 * cosLat
                let by = (b.latitude - coordinate.latitude) * 111320.0
                let dx = bx - ax
                let dy = by - ay
                let len2 = dx * dx + dy * dy
                if len2 < 0.25 { continue }

                let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                let px = ax + t * dx
                let py = ay + t * dy
                let distM = hypot(px, py)
                if distM > bestDistM { continue }

                let segBearing = bearingDegrees(from: a, to: b)
                let headingDiff = smallestAngleDiff(courseDeg, segBearing)
                if headingDiff >= maxHeadingDeltaDeg { continue }

                bestDistM = distM
                let snapLat = a.latitude + t * (b.latitude - a.latitude)
                let snapLon = a.longitude + t * (b.longitude - a.longitude)
                bestResult = LaneSnapResult(
                    snappedCoordinate: CLLocationCoordinate2D(latitude: snapLat, longitude: snapLon),
                    laneIndex: lane.laneIndex,
                    totalLanes: lane.totalLanes,
                    turnPermissions: lane.turnPermissions,
                    laneBearingDeg: segBearing,
                    lateralDistanceM: distM
                )
            }
        }
        return bestResult
    }

    // MARK: - Core OSM-to-HD-Lane Compiler
    private func compileHdTile(
        tileKey: String,
        roads: [OsmRoadGeometry],
        features: [OsmSuperMapFeature],
        isCompleteTile: Bool
    ) -> PrecomputedHdTile {
        // 1. Build quantized node adjacency graph (~2.2m grid) for intersection welding, bridge ramps & tapers
        var nodeDegree: [NodeGridKey: Int] = [:]
        var nodeHasGroundRoad: Set<NodeGridKey> = []
        var outgoingByNode: [NodeGridKey: [OutgoingEdge]] = [:]

        for road in roads where road.coordinates.count >= 2 {
            let isGround = !road.isBridge && !road.isTunnel && road.layer == 0
            var seenInWay = Set<NodeGridKey>()
            for c in road.coordinates {
                let nk = gridKey(for: c)
                if seenInWay.insert(nk).inserted {
                    nodeDegree[nk, default: 0] += 1
                    if isGround {
                        nodeHasGroundRoad.insert(nk)
                    }
                }
            }
            let first = road.coordinates[0]
            let second = road.coordinates[1]
            let startKey = gridKey(for: first)
            outgoingByNode[startKey, default: []].append(
                OutgoingEdge(way: road, outgoingBearingDeg: bearingDegrees(from: first, to: second))
            )

            if !road.isOneWay {
                let last = road.coordinates[road.coordinates.count - 1]
                let prev = road.coordinates[road.coordinates.count - 2]
                let endKey = gridKey(for: last)
                outgoingByNode[endKey, default: []].append(
                    OutgoingEdge(way: road, outgoingBearingDeg: bearingDegrees(from: last, to: prev))
                )
            }
        }

        var roadSurfaces: [PrecomputedRoadSurface] = []
        var laneDividers: [PrecomputedLaneDivider] = []
        var laneArrows: [PrecomputedLaneArrow] = []
        var laneCenterlines: [PrecomputedLaneCenterline] = []
        var roadLabels: [PrecomputedRoadLabel] = []
        var placedLabelCoords: [OsmCoord] = []

        roadSurfaces.reserveCapacity(roads.count)

        for road in roads where road.coordinates.count >= 2 {
            let totalLanes = max(1, road.lanes)
            let laneW = Self.effectiveLaneWidth(for: road, totalLanes: totalLanes)
            let roadWidthM = (totalLanes == 1) ? max(Self.singleAlleyWidthM, laneW) : (Double(totalLanes) * laneW)
            let refLat = road.coordinates[0].latitude

            let firstCoord = road.coordinates[0]
            let lastCoord = road.coordinates[road.coordinates.count - 1]
            let startKey = gridKey(for: firstCoord)
            let endKey = gridKey(for: lastCoord)
            let startDegree = nodeDegree[startKey] ?? 1
            let endDegree = nodeDegree[endKey] ?? 1
            let startIsIntersection = startDegree >= 2
            let endIsIntersection = endDegree >= 2

            // Bridge ramp transition: where an elevated bridge touches a ground road (or dead-ends), use flat butt cap
            // so bridge parapets NEVER draw a dark/white half-circle "pill" across the carriageway!
            let isElevated = road.isBridge || road.layer > 0
            let flatStart = isElevated ? (nodeHasGroundRoad.contains(startKey) || !startIsIntersection) : !startIsIntersection
            let flatEnd = isElevated ? (nodeHasGroundRoad.contains(endKey) || !endIsIntersection) : !endIsIntersection

            if road.isTunnel || road.layer < 0 {
                roadSurfaces.append(PrecomputedRoadSurface(
                    roadId: road.id,
                    coordinates: road.coordinates,
                    widthM: roadWidthM,
                    endWidthM: roadWidthM,
                    taperPolygonCoords: [],
                    taperCasingQuadCoords: [],
                    lanes: totalLanes,
                    isOneWay: road.isOneWay,
                    isMajor: road.isMajor,
                    layer: road.layer,
                    isBridge: road.isBridge,
                    isTunnel: true,
                    flatStartCap: true,
                    flatEndCap: true,
                    name: road.name
                ))
                laneDividers.append(PrecomputedLaneDivider(
                    roadId: road.id,
                    coordinates: road.coordinates,
                    kind: .tunnelCenterDashed,
                    layer: road.layer,
                    isBridge: false,
                    isTunnel: true
                ))
                continue
            }

            let totalLenM = polylineLengthMeters(road.coordinates)
            let approachBearing = bearingDegrees(
                from: road.coordinates[road.coordinates.count - 2],
                to: lastCoord
            )
            let outgoingAtEnd = (outgoingByNode[endKey] ?? []).filter { $0.way.id != road.id }
            let downstreamTargetLanes = detectTaperTargetLanes(
                currentWay: road,
                approachBearingDeg: approachBearing,
                outgoingEdges: outgoingAtEnd
            )
            let hasTaper = (downstreamTargetLanes != nil && downstreamTargetLanes != totalLanes && totalLenM >= 16.0)
            let endTotalLanes = downstreamTargetLanes ?? totalLanes
            let endLaneW = Self.effectiveLaneWidth(for: road, totalLanes: endTotalLanes)
            let endRoadWidthM = (endTotalLanes == 1) ? max(Self.singleAlleyWidthM, endLaneW) : (Double(endTotalLanes) * endLaneW)
            let startHalfW = roadWidthM * 0.5
            let endHalfW = endRoadWidthM * 0.5

            // Build self-intersection-free convex 4-vertex quad strips for 20m Taper Transition
            let taperAsphaltQuads: [OsmCoord]
            let taperCasingQuads: [OsmCoord]
            if hasTaper {
                let leftAsphalt = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: -startHalfW,
                    endOffsetM: -endHalfW,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let rightAsphalt = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: startHalfW,
                    endOffsetM: endHalfW,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                taperAsphaltQuads = Self.buildQuadStrip(left: leftAsphalt, right: rightAsphalt)

                let curbM = Self.outerCurbMarginM
                let leftCasing = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: -(startHalfW + curbM),
                    endOffsetM: -(endHalfW + curbM),
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let rightCasing = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: startHalfW + curbM,
                    endOffsetM: endHalfW + curbM,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                taperCasingQuads = Self.buildQuadStrip(left: leftCasing, right: rightCasing)
            } else {
                taperAsphaltQuads = []
                taperCasingQuads = []
            }

            roadSurfaces.append(PrecomputedRoadSurface(
                roadId: road.id,
                coordinates: road.coordinates,
                widthM: roadWidthM,
                endWidthM: endRoadWidthM,
                taperPolygonCoords: taperAsphaltQuads,
                taperCasingQuadCoords: taperCasingQuads,
                lanes: totalLanes,
                isOneWay: road.isOneWay,
                isMajor: road.isMajor,
                layer: road.layer,
                isBridge: road.isBridge,
                isTunnel: false,
                flatStartCap: flatStart,
                flatEndCap: flatEnd,
                name: road.name
            ))

            // For elevated bridges only, draw crisp white side parapets (`edge_solid_white`) strictly along left/right edges
            // (Ground road outer curbs are welded automatically in Stage 1 Casing Pass so side-street mouths NEVER get blocked!)
            if isElevated {
                let leftParapet = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: -startHalfW + 0.16,
                    endOffsetM: hasTaper ? (-endHalfW + 0.16) : (-startHalfW + 0.16),
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let rightParapet = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: startHalfW - 0.16,
                    endOffsetM: hasTaper ? (endHalfW - 0.16) : (startHalfW - 0.16),
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                laneDividers.append(PrecomputedLaneDivider(
                    roadId: road.id,
                    coordinates: leftParapet,
                    kind: .edgeSolidWhite,
                    layer: road.layer,
                    isBridge: true,
                    isTunnel: false
                ))
                laneDividers.append(PrecomputedLaneDivider(
                    roadId: road.id,
                    coordinates: rightParapet,
                    kind: .edgeSolidWhite,
                    layer: road.layer,
                    isBridge: true,
                    isTunnel: false
                ))
            }

            // 3. Internal N - 1 lane dividers (trimmed back cleanly from multi-road intersections)
            let trimStartM = (startDegree >= 3) ? 6.0 : (startIsIntersection ? 2.5 : 0.0)
            let trimEndM = ((endDegree >= 3) && !hasTaper) ? 6.0 : ((endIsIntersection && !hasTaper) ? 2.5 : 0.0)
            let dividerBaseCoords = trimPolylineMeters(road.coordinates, trimStartM: trimStartM, trimEndM: trimEndM)

            if dividerBaseCoords.count >= 2 && totalLanes >= 2 {
                if road.isOneWay {
                    for k in 1..<totalLanes {
                        let startOff = (-Double(totalLanes) * 0.5 + Double(k)) * laneW
                        let endOff: Double
                        if hasTaper {
                            let ratio = Double(k) / Double(totalLanes)
                            endOff = (-Double(endTotalLanes) * 0.5 + ratio * Double(endTotalLanes)) * endLaneW
                        } else {
                            endOff = startOff
                        }
                        let divCoords = applyTaperTransition(
                            dividerBaseCoords,
                            startOffsetM: startOff,
                            endOffsetM: endOff,
                            taperLengthM: Self.taperLengthM,
                            refLat: refLat
                        )
                        laneDividers.append(PrecomputedLaneDivider(
                            roadId: road.id,
                            coordinates: divCoords,
                            kind: .dashedWhite,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            isTunnel: false
                        ))
                    }
                } else if totalLanes == 2 {
                    // 2-lane two-way street (exact GOFA SuperMap look: single dashed yellow centerline!)
                    laneDividers.append(PrecomputedLaneDivider(
                        roadId: road.id,
                        coordinates: dividerBaseCoords,
                        kind: .dashedYellow,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        isTunnel: false
                    ))
                } else {
                    // Wide undivided two-way boulevard (>= 3 lanes): solid double-yellow median + dashed white same-direction dividers
                    let sepM = 0.24
                    let yellowLeft = offsetPolylineMeters(dividerBaseCoords, offsetM: -sepM, refLat: refLat)
                    let yellowRight = offsetPolylineMeters(dividerBaseCoords, offsetM: sepM, refLat: refLat)
                    laneDividers.append(PrecomputedLaneDivider(
                        roadId: road.id,
                        coordinates: yellowLeft,
                        kind: .centerDoubleYellow,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        isTunnel: false
                    ))
                    laneDividers.append(PrecomputedLaneDivider(
                        roadId: road.id,
                        coordinates: yellowRight,
                        kind: .centerDoubleYellow,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        isTunnel: false
                    ))

                    let halfLanes = max(1, totalLanes / 2)
                    let endHalfLanes = max(1, endTotalLanes / 2)
                    if halfLanes >= 2 {
                        for k in 1..<halfLanes {
                            let startD = Double(k) * laneW
                            let endD = hasTaper ? (Double(k) * (Double(endHalfLanes) / Double(halfLanes)) * endLaneW) : startD
                            let rightDash = applyTaperTransition(
                                dividerBaseCoords,
                                startOffsetM: startD,
                                endOffsetM: endD,
                                taperLengthM: Self.taperLengthM,
                                refLat: refLat
                            )
                            let leftDash = applyTaperTransition(
                                dividerBaseCoords,
                                startOffsetM: -startD,
                                endOffsetM: -endD,
                                taperLengthM: Self.taperLengthM,
                                refLat: refLat
                            )
                            laneDividers.append(PrecomputedLaneDivider(
                                roadId: road.id,
                                coordinates: rightDash,
                                kind: .dashedWhite,
                                layer: road.layer,
                                isBridge: road.isBridge,
                                isTunnel: false
                            ))
                            laneDividers.append(PrecomputedLaneDivider(
                                roadId: road.id,
                                coordinates: leftDash,
                                kind: .dashedWhite,
                                layer: road.layer,
                                isBridge: road.isBridge,
                                isTunnel: false
                            ))
                        }
                    }
                }
            }

            // 4. Automatic `turn:lanes` Inference & Lane Centerlines (powers Snap-to-Lane + Cyan Guidance + Arrows)
            let forwardLanes = road.isOneWay ? totalLanes : max(1, totalLanes / 2)
            let inferredTokens = inferTurnLanesIfMissing(
                for: road,
                at: lastCoord,
                outgoingWays: outgoingAtEnd.map { ($0.way, $0.outgoingBearingDeg) }
            )

            for k in 0..<forwardLanes {
                let startOff: Double
                let endOff: Double
                if road.isOneWay {
                    startOff = (-Double(totalLanes) * 0.5 + Double(k) + 0.5) * laneW
                    if hasTaper {
                        let ratio = (Double(k) + 0.5) / Double(totalLanes)
                        endOff = (-Double(endTotalLanes) * 0.5 + ratio * Double(endTotalLanes)) * endLaneW
                    } else {
                        endOff = startOff
                    }
                } else if totalLanes == 1 {
                    startOff = 0.0
                    endOff = 0.0
                } else {
                    startOff = (Double(k) + 0.5) * laneW
                    endOff = hasTaper ? ((Double(k) + 0.5) * (Double(max(1, endTotalLanes / 2)) / Double(forwardLanes)) * endLaneW) : startOff
                }
                let centerCoords = applyTaperTransition(
                    road.coordinates,
                    startOffsetM: startOff,
                    endOffsetM: endOff,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let tokenStr = inferredTokens[min(k, inferredTokens.count - 1)]
                let perms = tokenStr.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces).lowercased() }
                laneCenterlines.append(PrecomputedLaneCenterline(
                    roadId: road.id,
                    laneIndex: k,
                    totalLanes: forwardLanes,
                    turnPermissions: perms.isEmpty ? ["through"] : perms,
                    coordinates: centerCoords,
                    bearingDeg: approachBearing,
                    layer: road.layer,
                    isBridge: road.isBridge,
                    isTunnel: false
                ))

                if !road.isOneWay && totalLanes >= 2 {
                    let revCoords = Array(offsetPolylineMeters(road.coordinates, offsetM: -startOff, refLat: refLat).reversed())
                    let revBearing = (approachBearing + 180.0).truncatingRemainder(dividingBy: 360.0)
                    laneCenterlines.append(PrecomputedLaneCenterline(
                        roadId: -road.id,
                        laneIndex: k,
                        totalLanes: forwardLanes,
                        turnPermissions: ["through"],
                        coordinates: revCoords,
                        bearingDeg: revBearing,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        isTunnel: false
                    ))
                }
            }

            // 5. Place Painted Lane Direction Arrows 20m - 45m before true multi-branch intersections
            let hasMultiBranchJunction = outgoingAtEnd.count >= 2 || !road.turnLanes.isEmpty
            let shouldPlaceArrows = hasMultiBranchJunction && (road.isMajor || totalLanes >= 2) && totalLenM >= 24.0
            if shouldPlaceArrows {
                let targetBackM = min(40.0, max(20.0, min(28.0, totalLenM * 0.35)))
                let distAlongM = max(7.0, totalLenM - targetBackM)
                for k in 0..<forwardLanes {
                    let laneCenter = laneCenterlines.first { $0.roadId == road.id && $0.laneIndex == k }
                    guard let clCoords = laneCenter?.coordinates,
                          let sample = samplePolylineMeters(clCoords, atDistanceM: distAlongM) else { continue }
                    let tokenStr = inferredTokens[min(k, inferredTokens.count - 1)]
                    laneArrows.append(PrecomputedLaneArrow(
                        roadId: road.id,
                        coordinate: sample.coord,
                        headingDeg: sample.bearingDeg,
                        token: tokenStr,
                        laneIndex: k,
                        layer: road.layer,
                        isBridge: road.isBridge
                    ))
                }
            }

            // 6. Spaced Road Name Labels (rendered above asphalt & arrows with 2.0pt #1C2029 halo)
            if !road.name.isEmpty && totalLenM >= 32.0 && (road.isMajor || totalLanes >= 2) {
                if let mid = samplePolylineMeters(road.coordinates, atDistanceM: totalLenM * 0.5) {
                    let minSpacingM = road.isMajor ? 110.0 : 90.0
                    let tooClose = placedLabelCoords.contains { other in
                        approxMeters(from: mid.coord, to: other) < minSpacingM
                    }
                    if !tooClose {
                        placedLabelCoords.append(mid.coord)
                        roadLabels.append(PrecomputedRoadLabel(
                            roadId: road.id,
                            text: road.name,
                            coordinate: mid.coord,
                            tangentDeg: mid.bearingDeg,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            isMajor: road.isMajor
                        ))
                    }
                }
            }
        }

        // 7. Pre-snap Zebra Crosswalks & Traffic Signals to nearest ground/bridge road segment
        var crosswalks: [PrecomputedCrosswalk] = []
        var placedCrossingCoords: [OsmCoord] = []
        for f in features {
            let cosLat = max(0.2, cos(f.latitude * .pi / 180.0))
            var bestDistM = 20.0
            var bestMatch: PrecomputedCrosswalk? = nil

            for surf in roadSurfaces where !surf.isTunnel && surf.layer >= 0 && surf.coordinates.count >= 2 && surf.lanes >= 2 {
                for i in 0..<(surf.coordinates.count - 1) {
                    let a = surf.coordinates[i]
                    let b = surf.coordinates[i + 1]
                    let ax = (a.longitude - f.longitude) * 111320.0 * cosLat
                    let ay = (a.latitude - f.latitude) * 111320.0
                    let bx = (b.longitude - f.longitude) * 111320.0 * cosLat
                    let by = (b.latitude - f.latitude) * 111320.0
                    let dx = bx - ax
                    let dy = by - ay
                    let len2 = dx * dx + dy * dy
                    if len2 < 1e-4 { continue }
                    let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                    let d = hypot(ax + t * dx, ay + t * dy)
                    if d < bestDistM {
                        bestDistM = d
                        let snapC = OsmCoord(
                            latitude: a.latitude + t * (b.latitude - a.latitude),
                            longitude: a.longitude + t * (b.longitude - a.longitude)
                        )
                        bestMatch = PrecomputedCrosswalk(
                            id: f.id,
                            coordinate: snapC,
                            tangentDeg: bearingDegrees(from: a, to: b),
                            roadWidthM: surf.widthM,
                            isOneWay: surf.isOneWay,
                            isTrafficSignal: (f.kind == .trafficSignal),
                            layer: surf.layer,
                            isBridge: surf.isBridge
                        )
                    }
                }
            }

            if let hit = bestMatch {
                if !hit.isTrafficSignal {
                    let tooClose = placedCrossingCoords.contains { approxMeters(from: $0, to: hit.coordinate) < 13.0 }
                    if tooClose { continue }
                    placedCrossingCoords.append(hit.coordinate)
                }
                crosswalks.append(hit)
            }
        }

        let filteredArrows = laneArrows.filter { arrow in
            !crosswalks.contains { approxMeters(from: $0.coordinate, to: arrow.coordinate) < 9.0 }
        }

        return PrecomputedHdTile(
            tileKey: tileKey,
            updatedAt: Date(),
            isCompleteTile: isCompleteTile,
            roadSurfaces: roadSurfaces,
            laneDividers: laneDividers,
            laneArrows: filteredArrows,
            laneCenterlines: laneCenterlines,
            crosswalks: crosswalks,
            roadLabels: roadLabels
        )
    }

    private static func effectiveLaneWidth(for road: OsmRoadGeometry, totalLanes: Int) -> Double {
        if totalLanes <= 1 { return singleAlleyWidthM }
        if road.isMajor { return majorLaneWidthM }
        return standardLaneWidthM
    }

    private static func buildQuadStrip(left: [OsmCoord], right: [OsmCoord]) -> [OsmCoord] {
        let count = min(left.count, right.count)
        guard count >= 2 else { return [] }
        var quads: [OsmCoord] = []
        quads.reserveCapacity((count - 1) * 4)
        for i in 0..<(count - 1) {
            quads.append(left[i])
            quads.append(left[i + 1])
            quads.append(right[i + 1])
            quads.append(right[i])
        }
        return quads
    }

    // MARK: - Pillar 2: Automatic `turn:lanes` Fallback Inference
    func inferTurnLanesIfMissing(
        for way: OsmRoadGeometry,
        at intersectionNode: OsmCoord,
        outgoingWays: [(way: OsmRoadGeometry, outgoingBearingDeg: Double)]
    ) -> [String] {
        let forwardLanes = way.isOneWay ? max(1, way.lanes) : max(1, way.lanes / 2)

        if !way.turnLanes.isEmpty {
            if way.turnLanes.count == forwardLanes {
                return way.turnLanes
            }
            var normalized: [String] = []
            normalized.reserveCapacity(forwardLanes)
            for i in 0..<forwardLanes {
                normalized.append(way.turnLanes[min(i, way.turnLanes.count - 1)])
            }
            return normalized
        }

        guard way.coordinates.count >= 2 else {
            return Array(repeating: "through", count: forwardLanes)
        }
        let prevPt = way.coordinates[way.coordinates.count - 2]
        let approachBearing = bearingDegrees(from: prevPt, to: intersectionNode)

        var hasLeftBranch = false
        var hasRightBranch = false
        var hasThroughBranch = false

        for out in outgoingWays where out.way.id != way.id {
            let delta = signedAngleDelta(from: approachBearing, to: out.outgoingBearingDeg)
            if delta >= -135.0 && delta <= -35.0 {
                hasLeftBranch = true
            } else if delta >= 35.0 && delta <= 135.0 {
                hasRightBranch = true
            } else if abs(delta) < 35.0 {
                hasThroughBranch = true
            }
        }

        if !hasLeftBranch && !hasRightBranch {
            return Array(repeating: "through", count: forwardLanes)
        }

        if forwardLanes == 1 {
            var parts: [String] = []
            if hasLeftBranch { parts.append("left") }
            if hasThroughBranch || (!hasLeftBranch && !hasRightBranch) { parts.append("through") }
            if hasRightBranch { parts.append("right") }
            return [parts.isEmpty ? "through" : parts.joined(separator: ";")]
        }

        var result = Array(repeating: "through", count: forwardLanes)
        if hasLeftBranch {
            result[0] = (forwardLanes <= 2 && hasThroughBranch) ? "left;through" : "left"
        }
        if hasRightBranch {
            result[forwardLanes - 1] = hasThroughBranch ? "through;right" : "right"
        }
        return result
    }

    // MARK: - Pillar 1: 20m Linear Taper Transition & Meter-Exact WGS84 Parallel Offset
    private func detectTaperTargetLanes(
        currentWay: OsmRoadGeometry,
        approachBearingDeg: Double,
        outgoingEdges: [OutgoingEdge]
    ) -> Int? {
        var bestEdge: OutgoingEdge? = nil
        var bestDiff = 34.0
        for edge in outgoingEdges {
            guard edge.way.layer == currentWay.layer,
                  edge.way.isBridge == currentWay.isBridge,
                  edge.way.isOneWay == currentWay.isOneWay else { continue }
            let diff = smallestAngleDiff(approachBearingDeg, edge.outgoingBearingDeg)
            if diff < bestDiff {
                bestDiff = diff
                bestEdge = edge
            }
        }
        guard let target = bestEdge, target.way.lanes != currentWay.lanes else { return nil }
        return max(1, target.way.lanes)
    }

    func applyTaperTransition(
        _ coords: [OsmCoord],
        startOffsetM: Double,
        endOffsetM: Double,
        taperLengthM: Double = 20.0,
        refLat: Double
    ) -> [OsmCoord] {
        guard coords.count >= 2 else { return coords }
        if abs(endOffsetM - startOffsetM) < 0.05 {
            return offsetPolylineMeters(coords, offsetM: startOffsetM, refLat: refLat)
        }

        let totalLenM = polylineLengthMeters(coords)
        let effectiveTaperM = min(taperLengthM, totalLenM * 0.85)
        let taperStartDistM = max(0.0, totalLenM - effectiveTaperM)

        var dense: [(coord: OsmCoord, distM: Double)] = []
        var walkedM = 0.0
        dense.append((coords[0], 0.0))
        for i in 0..<(coords.count - 1) {
            let a = coords[i]
            let b = coords[i + 1]
            let segLen = approxMeters(from: a, to: b)
            if segLen < 1e-4 { continue }
            let segEnd = walkedM + segLen
            if segEnd > taperStartDistM {
                let subSteps = max(2, Int(ceil(segLen / 3.5)))
                for s in 1...subSteps {
                    let frac = Double(s) / Double(subSteps)
                    let c = OsmCoord(
                        latitude: a.latitude + frac * (b.latitude - a.latitude),
                        longitude: a.longitude + frac * (b.longitude - a.longitude)
                    )
                    dense.append((c, walkedM + frac * segLen))
                }
            } else {
                dense.append((b, segEnd))
            }
            walkedM = segEnd
        }

        let denseCoords = dense.map { $0.coord }
        let offsetsM: [Double] = dense.map { item in
            if item.distM <= taperStartDistM || effectiveTaperM <= 0.1 {
                return startOffsetM
            }
            let t = max(0.0, min(1.0, (item.distM - taperStartDistM) / effectiveTaperM))
            return startOffsetM + (endOffsetM - startOffsetM) * t
        }
        return offsetPolylineMetersVariable(denseCoords, offsetsM: offsetsM, refLat: refLat)
    }

    private func offsetPolylineMeters(_ coords: [OsmCoord], offsetM: Double, refLat: Double) -> [OsmCoord] {
        guard coords.count >= 2, abs(offsetM) > 0.01 else { return coords }
        return offsetPolylineMetersVariable(coords, offsetsM: Array(repeating: offsetM, count: coords.count), refLat: refLat)
    }

    private func offsetPolylineMetersVariable(_ coords: [OsmCoord], offsetsM: [Double], refLat: Double) -> [OsmCoord] {
        guard coords.count >= 2, coords.count == offsetsM.count else { return coords }
        let mPerDegLat = 111320.0
        let mPerDegLon = max(20000.0, 111320.0 * cos(refLat * .pi / 180.0))
        let baseLat = coords[0].latitude
        let baseLon = coords[0].longitude

        let pts: [(x: Double, y: Double)] = coords.map {
            (($0.longitude - baseLon) * mPerDegLon, ($0.latitude - baseLat) * mPerDegLat)
        }

        var out: [OsmCoord] = []
        out.reserveCapacity(coords.count)
        for i in 0..<pts.count {
            var rx = 0.0
            var ry = 0.0
            if i > 0 {
                let dx = pts[i].x - pts[i - 1].x
                let dy = pts[i].y - pts[i - 1].y
                let l = max(1e-5, hypot(dx, dy))
                rx += dy / l
                ry += -dx / l
            }
            if i < pts.count - 1 {
                let dx = pts[i + 1].x - pts[i].x
                let dy = pts[i + 1].y - pts[i].y
                let l = max(1e-5, hypot(dx, dy))
                rx += dy / l
                ry += -dx / l
            }
            let rl = max(1e-5, hypot(rx, ry))
            let nx = rx / rl
            let ny = ry / rl
            let off = offsetsM[i]
            let ox = pts[i].x + nx * off
            let oy = pts[i].y + ny * off
            out.append(OsmCoord(
                latitude: baseLat + oy / mPerDegLat,
                longitude: baseLon + ox / mPerDegLon
            ))
        }
        return out
    }

    // MARK: - Geometric Helpers
    private func gridKey(for c: OsmCoord) -> NodeGridKey {
        NodeGridKey(
            latQ: Int((c.latitude * 45000.0).rounded()),
            lonQ: Int((c.longitude * 45000.0).rounded())
        )
    }

    private func approxMeters(from a: OsmCoord, to b: OsmCoord) -> Double {
        let cosLat = max(0.2, cos(((a.latitude + b.latitude) * 0.5) * .pi / 180.0))
        let dx = (b.longitude - a.longitude) * 111320.0 * cosLat
        let dy = (b.latitude - a.latitude) * 111320.0
        return hypot(dx, dy)
    }

    private func polylineLengthMeters(_ coords: [OsmCoord]) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0..<(coords.count - 1) {
            total += approxMeters(from: coords[i], to: coords[i + 1])
        }
        return total
    }

    private func samplePolylineMeters(_ coords: [OsmCoord], atDistanceM target: Double) -> (coord: OsmCoord, bearingDeg: Double)? {
        guard coords.count >= 2 else { return nil }
        var walked = 0.0
        for i in 0..<(coords.count - 1) {
            let a = coords[i]
            let b = coords[i + 1]
            let segLen = approxMeters(from: a, to: b)
            if segLen < 1e-4 { continue }
            if walked + segLen >= target {
                let t = max(0.0, min(1.0, (target - walked) / segLen))
                let c = OsmCoord(
                    latitude: a.latitude + t * (b.latitude - a.latitude),
                    longitude: a.longitude + t * (b.longitude - a.longitude)
                )
                return (c, bearingDegrees(from: a, to: b))
            }
            walked += segLen
        }
        let a = coords[coords.count - 2]
        let b = coords[coords.count - 1]
        return (b, bearingDegrees(from: a, to: b))
    }

    private func trimPolylineMeters(_ coords: [OsmCoord], trimStartM: Double, trimEndM: Double) -> [OsmCoord] {
        guard coords.count >= 2 else { return coords }
        let total = polylineLengthMeters(coords)
        guard total > trimStartM + trimEndM + 3.0 else { return [] }
        let startD = max(0.0, trimStartM)
        let endD = max(startD + 1.0, total - trimEndM)

        var out: [OsmCoord] = []
        if let sp = samplePolylineMeters(coords, atDistanceM: startD) {
            out.append(sp.coord)
        }
        var walked = 0.0
        for i in 0..<(coords.count - 1) {
            let segLen = approxMeters(from: coords[i], to: coords[i + 1])
            walked += segLen
            if walked > startD && walked < endD {
                out.append(coords[i + 1])
            }
        }
        if let ep = samplePolylineMeters(coords, atDistanceM: endD) {
            out.append(ep.coord)
        }
        return out
    }

    private func bearingDegrees(from a: OsmCoord, to b: OsmCoord) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return deg >= 0 ? deg : deg + 360.0
    }

    private func signedAngleDelta(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360.0)
        if d > 180.0 { d -= 360.0 }
        if d < -180.0 { d += 360.0 }
        return d
    }

    private func smallestAngleDiff(_ a: Double, _ b: Double) -> Double {
        abs(signedAngleDelta(from: a, to: b))
    }

    private func coordInside(_ c: OsmCoord, s: Double, w: Double, n: Double, e: Double) -> Bool {
        c.latitude >= s && c.latitude <= n && c.longitude >= w && c.longitude <= e
    }

    private func polylineIntersects(_ coords: [OsmCoord], s: Double, w: Double, n: Double, e: Double) -> Bool {
        for c in coords {
            if coordInside(c, s: s, w: w, n: n, e: e) {
                return true
            }
        }
        return false
    }
}
