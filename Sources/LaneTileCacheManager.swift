import Foundation
import CoreLocation
import MapKit

// MARK: - Slippy Map Tile Key (Zoom 15 Spatial Grid)
struct SlippyTileKey: Hashable, Codable {
    let z: Int
    let x: Int
    let y: Int

    var tileKey: String { "\(z)/\(x)/\(y)" }
    var fileName: String { "v6_\(z)_\(x)_\(y).json" }

    static func centerCoordinate(forTileKey rawKey: String) -> CLLocationCoordinate2D? {
        let parts = rawKey.split(separator: "/")
        guard parts.count == 3,
              let z = Int(parts[0]),
              let x = Int(parts[1]),
              let y = Int(parts[2]) else { return nil }
        let b = SlippyTileKey(z: z, x: x, y: y).boundingBox()
        return CLLocationCoordinate2D(latitude: (b.south + b.north) * 0.5, longitude: (b.west + b.east) * 0.5)
    }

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
        let rawMinX = min(nw.x, se.x)
        let rawMaxX = max(nw.x, se.x)
        let rawMinY = min(nw.y, se.y)
        let rawMaxY = max(nw.y, se.y)
        let midX = (rawMinX + rawMaxX) / 2
        let midY = (rawMinY + rawMaxY) / 2
        let maxIdx = Int(pow(2.0, Double(zoom))) - 1

        // Centered up to 5x5 Z15 grid (~6.1km x 6.1km) sorted radially from viewport center outward for full 3D pitch horizon coverage
        let spanX = min(4, rawMaxX - rawMinX)
        let spanY = min(4, rawMaxY - rawMinY)
        let startX = max(0, min(maxIdx - spanX, midX - spanX / 2))
        let startY = max(0, min(maxIdx - spanY, midY - spanY / 2))
        var keys: [SlippyTileKey] = []
        for x in startX...(startX + spanX) {
            for y in startY...(startY + spanY) {
                keys.append(SlippyTileKey(z: zoom, x: x, y: y))
            }
        }
        keys.sort { a, b in
            let da = (a.x - midX) * (a.x - midX) + (a.y - midY) * (a.y - midY)
            let db = (b.x - midX) * (b.x - midX) + (b.y - midY) * (b.y - midY)
            return da < db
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
    case solidWhite = "lane_solid_white"
    case edgeSolidWhite = "edge_solid_white"
    case tunnelCenterDashed = "tunnel_center_dashed"
    case intersectionGuideArc = "intersection_guide_arc"
}

enum MapVnSignKind: Codable, Equatable {
    case speedLimit(Int)
    case noEntry
    case noLeftTurn
    case noRightTurn
    case noUTurn
    case noMoto
    case noCars
    case noStopping
    case stop
    case giveWay
    case roundabout
    case laneAllocation
    case pedestrianCrossing
    case sharpCurveLeft
    case sharpCurveRight
    case intersectionAhead
    case speedBump
    case speedCamera(Int?)
    case redLightCamera
}

struct PrecomputedMapSign: Codable, Equatable {
    let id: String
    let coordinate: OsmCoord
    let kind: MapVnSignKind
    /// 3 = top priority (Z13.6+), 2 = arterial/junction (Z14.5+), 1 = street detail (Z15.2+)
    let priority: Int
    let layer: Int
    let isBridge: Bool
}

struct PrecomputedStopBar: Codable, Equatable {
    let roadId: Int64
    let startCoord: OsmCoord
    let endCoord: OsmCoord
    let layer: Int
    let isBridge: Bool
}

struct PrecomputedGoreChevron: Codable, Equatable {
    let id: String
    let boundaryCoords: [OsmCoord]
    let chevronStrokes: [[OsmCoord]]
    let layer: Int
    let isBridge: Bool
}

struct PrecomputedRoadSurface: Codable, Equatable {
    let roadId: Int64
    let coordinates: [OsmCoord]
    let startWidthM: Double
    let widthM: Double
    let endWidthM: Double
    /// Convex 4-vertex quad strips `[L_i, L_{i+1}, R_{i+1}, R_i, ...]` for smooth bidirectional cosine taper
    let taperPolygonCoords: [OsmCoord]
    let taperCasingQuadCoords: [OsmCoord]
    let lanes: Int
    let isOneWay: Bool
    let isMajor: Bool
    let layer: Int
    let isBridge: Bool
    let isTunnel: Bool
    let flatStartCap: Bool
    let flatEndCap: Bool
    /// Explicit welded join disk radii (`0` at bridge-ground transitions & tapered continuations -> ZERO white semi-circle rings!)
    let startRoundCapRadiusM: Double
    let endRoundCapRadiusM: Double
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
    /// Point 4m forward along the exact snapped road segment for zero-error screen-space alignment
    var endDirCoord: OsmCoord? = nil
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

struct PrecomputedMapGantry: Codable, Equatable {
    let id: String
    let leftFootCoord: OsmCoord
    let rightFootCoord: OsmCoord
    let headingDeg: Double
    let laneCount: Int
    let turnTokens: [String]
    let roadName: String
    let speedLimitKmh: Int
    let isExpresswayGreen: Bool
    let hasCamera: Bool
    let layer: Int
}

struct Precomputed3DBuilding: Codable, Equatable {
    let id: Int64
    let footprint: [OsmCoord]
    let heightMeters: Double
    let name: String
    let isSyntheticBlock: Bool
}

struct PrecomputedLandArea: Codable, Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let isWater: Bool
    let ribbonWidthMeters: Double
    let name: String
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
    let stopBars: [PrecomputedStopBar]
    let goreChevrons: [PrecomputedGoreChevron]
    let mapSigns: [PrecomputedMapSign]
    let roadLabels: [PrecomputedRoadLabel]
    var mapGantries: [PrecomputedMapGantry] = []
    var buildings3D: [Precomputed3DBuilding] = []
    var landAreas: [PrecomputedLandArea] = []
}

struct LaneSnapResult: Equatable {
    var roadId: Int64 = 0
    let snappedCoordinate: CLLocationCoordinate2D
    let laneIndex: Int
    let totalLanes: Int
    let turnPermissions: [String]
    let laneBearingDeg: Double
    let lateralDistanceM: Double

    static func == (lhs: LaneSnapResult, rhs: LaneSnapResult) -> Bool {
        lhs.roadId == rhs.roadId &&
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
    // Strictly locked uniform lane width (`3.20m` everywhere) so lanes NEVER look wide in one block and narrow in the next!
    static let majorLaneWidthM: Double = 3.20
    static let standardLaneWidthM: Double = 3.20
    static let singleAlleyWidthM: Double = 3.60
    static let outerCurbMarginM: Double = 0.22
    static let taperLengthM: Double = 18.0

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

    private struct IncidentWayEnd {
        let way: OsmRoadGeometry
        /// Bearing pointing AWAY from the shared junction node along `way`
        let awayBearingDeg: Double
        let nominalWidthM: Double
        let nominalLanes: Int
    }

    private let memoryCache = NSCache<NSString, CachedTileBox>()
    private let diskQueue = DispatchQueue(label: "vn.laneview.hd.tilecache.v2", qos: .utility)
    private let diskDirURL: URL?
    private let tileTtlSeconds: TimeInterval = 7 * 24 * 3600

    private init() {
        memoryCache.countLimit = 110
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            // v6 directory invalidates all older flat / partial tiles and enables full 3D buildings, gantries & seamless curbs
            let dir = caches.appendingPathComponent("laneview_hd_tiles_z15_v6", isDirectory: true)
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
        areas: [OsmAreaPolygon] = [],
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
                areas: areas,
                isCompleteTile: completeSet.contains(centerKey)
            )

            var builtTiles: [PrecomputedHdTile] = []
            builtTiles.reserveCapacity(targetKeys.count)

            for key in targetKeys {
                let bbox = key.boundingBox()
                let pad = 0.0012
                let s = bbox.south - pad
                let n = bbox.north + pad
                let w = bbox.west - pad
                let e = bbox.east + pad

                let subSurfaces = masterTile.roadSurfaces.filter { self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e) }
                if subSurfaces.isEmpty && key != centerKey { continue }
                let subRoadIds = Set(subSurfaces.map { $0.roadId })
                let subDividers = masterTile.laneDividers.filter {
                    subRoadIds.contains($0.roadId) || ($0.kind == .intersectionGuideArc && self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e))
                }
                let subArrows = masterTile.laneArrows.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subCenterlines = masterTile.laneCenterlines.filter { subRoadIds.contains($0.roadId) || subRoadIds.contains(-$0.roadId) }
                let subCrosswalks = masterTile.crosswalks.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subStopBars = masterTile.stopBars.filter { self.coordInside($0.startCoord, s: s, w: w, n: n, e: e) }
                let subGores = masterTile.goreChevrons.filter { self.polylineIntersects($0.boundaryCoords, s: s, w: w, n: n, e: e) }
                let subSigns = masterTile.mapSigns.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subLabels = masterTile.roadLabels.filter { self.coordInside($0.coordinate, s: s, w: w, n: n, e: e) }
                let subGantries = masterTile.mapGantries.filter { self.coordInside($0.leftFootCoord, s: s, w: w, n: n, e: e) || self.coordInside($0.rightFootCoord, s: s, w: w, n: n, e: e) }
                let subBuildings = masterTile.buildings3D.filter { self.polylineIntersects($0.footprint, s: s, w: w, n: n, e: e) }
                let subLandAreas = masterTile.landAreas.filter { self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e) }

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
                    stopBars: subStopBars,
                    goreChevrons: subGores,
                    mapSigns: subSigns,
                    roadLabels: subLabels,
                    mapGantries: subGantries,
                    buildings3D: subBuildings,
                    landAreas: subLandAreas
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

    // MARK: - Snap-to-Lane (Real-Time GPS Centerline Lock with Multi-Tile & Continuity Bonus)
    func snapToNearestLane(
        coordinate: CLLocationCoordinate2D,
        courseDeg: Double,
        maxRadiusM: Double = 5.2,
        maxHeadingDeltaDeg: Double = 30.0,
        preferredRoadId: Int64? = nil
    ) -> LaneSnapResult? {
        let key = SlippyTileKey.tileKey(for: coordinate, zoom: 15)
        var candidateTiles: [PrecomputedHdTile] = []
        var seenKeys = Set<String>()
        if let hit = cachedTile(for: key) {
            candidateTiles.append(hit)
            seenKeys.insert(hit.tileKey)
        }
        let snapTiles = TelemetryStore.shared.snapshot.hdTiles
        for t in snapTiles where seenKeys.insert(t.tileKey).inserted {
            if t.tileKey == key.tileKey {
                candidateTiles.insert(t, at: 0)
            } else if let tc = SlippyTileKey.centerCoordinate(forTileKey: t.tileKey) {
                let dDeg = hypot(tc.latitude - coordinate.latitude, tc.longitude - coordinate.longitude)
                if dDeg <= 0.018 {
                    candidateTiles.append(t)
                }
            }
        }
        guard !candidateTiles.isEmpty else { return nil }

        let cosLat = max(0.2, cos(coordinate.latitude * .pi / 180.0))
        var bestResult: LaneSnapResult? = nil
        var bestScore = maxRadiusM + 3.0

        for activeTile in candidateTiles.prefix(5) {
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
                    if len2 < 0.20 { continue }

                    let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                    let px = ax + t * dx
                    let py = ay + t * dy
                    let distM = hypot(px, py)
                    if distM > maxRadiusM { continue }

                    let segBearing = bearingDegrees(from: a, to: b)
                    let headingDiff = smallestAngleDiff(courseDeg, segBearing)
                    if headingDiff >= maxHeadingDeltaDeg { continue }

                    let roadBonus = (preferredRoadId != nil && lane.roadId == preferredRoadId) ? 1.35 : 0.0
                    let score = distM + headingDiff * 0.06 - roadBonus
                    if score >= bestScore { continue }

                    bestScore = score
                    let snapLat = a.latitude + t * (b.latitude - a.latitude)
                    let snapLon = a.longitude + t * (b.longitude - a.longitude)
                    bestResult = LaneSnapResult(
                        roadId: lane.roadId,
                        snappedCoordinate: CLLocationCoordinate2D(latitude: snapLat, longitude: snapLon),
                        laneIndex: lane.laneIndex,
                        totalLanes: lane.totalLanes,
                        turnPermissions: lane.turnPermissions,
                        laneBearingDeg: segBearing,
                        lateralDistanceM: distM
                    )
                }
            }
        }
        return bestResult
    }

    /// Propagates uniform corridor lane counts across fragmented OSM ways of the same street/continuation
    /// so continuous avenues NEVER pinch and balloon (`chỗ hẹp chỗ to`) when middle OSM segments omit `lanes=*`!
    private func harmonizeCorridorLanes(_ rawRoads: [OsmRoadGeometry]) -> [OsmRoadGeometry] {
        guard rawRoads.count >= 2 else { return rawRoads }
        var lanesByIdx = rawRoads.map { max(1, $0.lanes) }

        struct EndRef {
            let idx: Int
            let awayBearing: Double
        }
        var endsByNode: [NodeGridKey: [EndRef]] = [:]
        for (idx, r) in rawRoads.enumerated() where r.coordinates.count >= 2 && !r.isRoundabout {
            let sKey = gridKey(for: r.coordinates[0])
            let sAway = bearingDegrees(from: r.coordinates[0], to: r.coordinates[1])
            endsByNode[sKey, default: []].append(EndRef(idx: idx, awayBearing: sAway))

            let n = r.coordinates.count
            let eKey = gridKey(for: r.coordinates[n - 1])
            let eAway = bearingDegrees(from: r.coordinates[n - 1], to: r.coordinates[n - 2])
            endsByNode[eKey, default: []].append(EndRef(idx: idx, awayBearing: eAway))
        }

        for _ in 0..<3 {
            var updated = lanesByIdx
            for (idx, r) in rawRoads.enumerated() where r.coordinates.count >= 2 && !r.isRoundabout {
                let curL = lanesByIdx[idx]
                let n = r.coordinates.count
                let sKey = gridKey(for: r.coordinates[0])
                let eKey = gridKey(for: r.coordinates[n - 1])
                let sTargetAway = (bearingDegrees(from: r.coordinates[0], to: r.coordinates[1]) + 180.0).truncatingRemainder(dividingBy: 360.0)
                let eTargetAway = bearingDegrees(from: r.coordinates[n - 2], to: r.coordinates[n - 1])
                let normName = r.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                func matchingCorridorNeighborLanes(at nodeKey: NodeGridKey, targetAway: Double) -> Int? {
                    guard let candidates = endsByNode[nodeKey] else { return nil }
                    var bestL: Int? = nil
                    var bestDiff = 24.0
                    for cand in candidates where cand.idx != idx {
                        let other = rawRoads[cand.idx]
                        guard other.isOneWay == r.isOneWay,
                              other.isBridge == r.isBridge,
                              other.isTunnel == r.isTunnel,
                              other.layer == r.layer,
                              !other.isRoundabout else { continue }
                        let otherName = other.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let sameNamedStreet = !normName.isEmpty && normName == otherName
                        let sameClassContinuation = (other.highwayType == r.highwayType) && (candidates.count == 2)
                        guard sameNamedStreet || sameClassContinuation else { continue }
                        let diff = smallestAngleDiff(cand.awayBearing, targetAway)
                        if diff < bestDiff {
                            bestDiff = diff
                            bestL = lanesByIdx[cand.idx]
                        }
                    }
                    return bestL
                }

                let upL = matchingCorridorNeighborLanes(at: sKey, targetAway: sTargetAway)
                let dnL = matchingCorridorNeighborLanes(at: eKey, targetAway: eTargetAway)
                if let u = upL, let d = dnL, u == d, u != curL {
                    updated[idx] = u
                } else if !normName.isEmpty {
                    let bestNeighbor = max(upL ?? curL, dnL ?? curL)
                    if bestNeighbor > curL && (bestNeighbor - curL) <= 2 && polylineLengthMeters(r.coordinates) <= 260.0 {
                        updated[idx] = bestNeighbor
                    }
                }
            }
            lanesByIdx = updated
        }

        return rawRoads.enumerated().map { idx, r in
            let finalL = lanesByIdx[idx]
            guard finalL != r.lanes else { return r }
            return OsmRoadGeometry(
                id: r.id,
                coordinates: r.coordinates,
                lanes: finalL,
                isOneWay: r.isOneWay,
                isMajor: r.isMajor,
                layer: r.layer,
                isBridge: r.isBridge,
                isTunnel: r.isTunnel,
                highwayType: r.highwayType,
                name: r.name,
                turnLanes: r.turnLanes,
                maxspeedKmh: r.maxspeedKmh,
                isRoundabout: r.isRoundabout,
                noMotorbike: r.noMotorbike,
                noCar: r.noCar
            )
        }
    }

    /// Snaps micro-gaps (`<= 4.2m`) at dead-end OSM way mouths onto nearby road vertices AND runs
    /// junction-locked Chaikin curve smoothing so roads connect 100% seamlessly with ZERO jagged kinks (`không lổm chổm`)!
    private func weldAndSmoothRoadNetwork(_ inputRoads: [OsmRoadGeometry]) -> [OsmRoadGeometry] {
        guard !inputRoads.isEmpty else { return inputRoads }

        var vertexCount: [NodeGridKey: Int] = [:]
        var canonicalCoordByKey: [NodeGridKey: OsmCoord] = [:]
        for r in inputRoads where r.coordinates.count >= 2 {
            var seen = Set<NodeGridKey>()
            for c in r.coordinates {
                let k = gridKey(for: c)
                if canonicalCoordByKey[k] == nil {
                    canonicalCoordByKey[k] = c
                }
                if seen.insert(k).inserted {
                    vertexCount[k, default: 0] += 1
                }
            }
        }

        // 1. Micro-Gap Endpoint Welding (connects OSM streets stopping 0.5m..4.2m short of a junction!)
        let welded: [OsmRoadGeometry] = inputRoads.map { r in
            guard r.coordinates.count >= 2 else { return r }
            var coords = r.coordinates
            for endIdx in [0, coords.count - 1] {
                let c = coords[endIdx]
                let k = gridKey(for: c)
                if let canon = canonicalCoordByKey[k], (vertexCount[k] ?? 1) >= 2 {
                    coords[endIdx] = canon
                } else {
                    // Search adjacent 3x3 quantized cells (~4.5m radius) for an existing shared road vertex
                    var bestTarget: OsmCoord? = nil
                    var bestD = 4.2
                    for dLat in -2...2 {
                        for dLon in -2...2 {
                            let nk = NodeGridKey(latQ: k.latQ + dLat, lonQ: k.lonQ + dLon)
                            if let cand = canonicalCoordByKey[nk], (vertexCount[nk] ?? 0) >= 1, nk != k {
                                let d = approxMeters(from: c, to: cand)
                                if d > 0.05 && d < bestD {
                                    bestD = d
                                    bestTarget = cand
                                }
                            }
                        }
                    }
                    if let snapTarget = bestTarget {
                        coords[endIdx] = snapTarget
                    }
                }
            }

            // 2. Junction-Locked Chaikin Curve Polish (smooths angular 12°..75° bends while keeping all junction nodes 100% fixed!)
            guard coords.count >= 3 else {
                return coords == r.coordinates ? r : OsmRoadGeometry(
                    id: r.id, coordinates: coords, lanes: r.lanes, isOneWay: r.isOneWay, isMajor: r.isMajor,
                    layer: r.layer, isBridge: r.isBridge, isTunnel: r.isTunnel, highwayType: r.highwayType,
                    name: r.name, turnLanes: r.turnLanes, maxspeedKmh: r.maxspeedKmh,
                    isRoundabout: r.isRoundabout, noMotorbike: r.noMotorbike, noCar: r.noCar
                )
            }

            var smoothed: [OsmCoord] = [coords[0]]
            smoothed.reserveCapacity(coords.count * 2)
            for i in 1..<(coords.count - 1) {
                let prev = coords[i - 1]
                let cur = coords[i]
                let next = coords[i + 1]
                let nk = gridKey(for: cur)
                let isSharedJunction = (vertexCount[nk] ?? 1) >= 2
                let d1 = approxMeters(from: prev, to: cur)
                let d2 = approxMeters(from: cur, to: next)
                if isSharedJunction || d1 < 3.2 || d2 < 3.2 {
                    smoothed.append(cur)
                } else {
                    let b1 = bearingDegrees(from: prev, to: cur)
                    let b2 = bearingDegrees(from: cur, to: next)
                    let turn = smallestAngleDiff(b1, b2)
                    if turn >= 9.0 && turn <= 78.0 {
                        let f1 = min(0.26, 4.5 / d1)
                        let f2 = min(0.26, 4.5 / d2)
                        let q1 = OsmCoord(
                            latitude: cur.latitude + (prev.latitude - cur.latitude) * f1,
                            longitude: cur.longitude + (prev.longitude - cur.longitude) * f1
                        )
                        let q2 = OsmCoord(
                            latitude: cur.latitude + (next.latitude - cur.latitude) * f2,
                            longitude: cur.longitude + (next.longitude - cur.longitude) * f2
                        )
                        smoothed.append(q1)
                        smoothed.append(q2)
                    } else {
                        smoothed.append(cur)
                    }
                }
            }
            smoothed.append(coords[coords.count - 1])
            return OsmRoadGeometry(
                id: r.id, coordinates: smoothed, lanes: r.lanes, isOneWay: r.isOneWay, isMajor: r.isMajor,
                layer: r.layer, isBridge: r.isBridge, isTunnel: r.isTunnel, highwayType: r.highwayType,
                name: r.name, turnLanes: r.turnLanes, maxspeedKmh: r.maxspeedKmh,
                isRoundabout: r.isRoundabout, noMotorbike: r.noMotorbike, noCar: r.noCar
            )
        }
        return welded
    }

    /// Extracts sub-polylines for every surviving arc-length interval `[s0, s1]` after subtracting `[cut0, cut1]` junction/crosswalk boxes!
    private func extractSubPolylines(from coords: [OsmCoord], intervals: [(Double, Double)]) -> [[OsmCoord]] {
        guard coords.count >= 2, !intervals.isEmpty else { return [] }
        var out: [[OsmCoord]] = []
        for (s0, s1) in intervals where s1 - s0 >= 1.6 {
            var piece: [OsmCoord] = []
            if let p0 = samplePolylineMeters(coords, atDistanceM: s0) {
                piece.append(p0.coord)
            }
            var walked = 0.0
            for i in 0..<(coords.count - 1) {
                let segLen = approxMeters(from: coords[i], to: coords[i + 1])
                walked += segLen
                if walked > s0 + 0.25 && walked < s1 - 0.25 {
                    piece.append(coords[i + 1])
                }
            }
            if let p1 = samplePolylineMeters(coords, atDistanceM: s1) {
                if let last = piece.last, approxMeters(from: last, to: p1.coord) < 0.15 {
                    piece[piece.count - 1] = p1.coord
                } else {
                    piece.append(p1.coord)
                }
            }
            if piece.count >= 2 {
                out.append(piece)
            }
        }
        return out
    }

    private func subtractArcIntervals(totalLen: Double, cuts: [(Double, Double)]) -> [(Double, Double)] {
        guard totalLen > 1.5 else { return [] }
        var spans: [(Double, Double)] = [(0.0, totalLen)]
        for (c0, c1) in cuts where c1 > c0 {
            var next: [(Double, Double)] = []
            for (a, b) in spans {
                if c1 <= a || c0 >= b {
                    next.append((a, b))
                } else {
                    if c0 - a >= 1.6 { next.append((a, c0)) }
                    if b - c1 >= 1.6 { next.append((c1, b)) }
                }
            }
            spans = next
        }
        return spans
    }

    // MARK: - Core OSM-to-HD-Lane Compiler (Seamless Welded Curbs + Overlap-Free 3D Intersections + Full 3D Map Blocks)
    private func compileHdTile(
        tileKey: String,
        roads rawInputRoads: [OsmRoadGeometry],
        features: [OsmSuperMapFeature],
        areas: [OsmAreaPolygon] = [],
        isCompleteTile: Bool
    ) -> PrecomputedHdTile {
        let roads = weldAndSmoothRoadNetwork(harmonizeCorridorLanes(rawInputRoads))
        // 1. Build quantized node adjacency graph (~2.2m grid) INCLUDING interior cross-street intersections!
        var nodeDegree: [NodeGridKey: Int] = [:]
        var nodeHasGroundRoad: Set<NodeGridKey> = []
        var nodeHasBridgeRoad: Set<NodeGridKey> = []
        var outgoingByNode: [NodeGridKey: [OutgoingEdge]] = [:]
        var incidentByNode: [NodeGridKey: [IncidentWayEnd]] = [:]
        var nodeBearingsAndHalfW: [NodeGridKey: [(roadId: Int64, layer: Int, awayBearing: Double, halfW: Double, isMajor: Bool)]] = [:]

        for road in roads where road.coordinates.count >= 2 {
            let isGround = !road.isBridge && !road.isTunnel && road.layer == 0
            let isBridge = road.isBridge || road.layer > 0
            let totalLanes = max(1, road.lanes)
            let laneW = Self.effectiveLaneWidth(for: road, totalLanes: totalLanes)
            let nomW = (totalLanes == 1) ? max(Self.singleAlleyWidthM, laneW) : (Double(totalLanes) * laneW)
            let halfW = nomW * 0.5
            let effGrade = road.isTunnel ? min(-1, road.layer) : (isBridge ? max(1, road.layer) : road.layer)

            var seenInWay = Set<NodeGridKey>()
            for idx in 0..<road.coordinates.count {
                let c = road.coordinates[idx]
                let nk = gridKey(for: c)
                if seenInWay.insert(nk).inserted {
                    nodeDegree[nk, default: 0] += 1
                    if isGround { nodeHasGroundRoad.insert(nk) }
                    if isBridge { nodeHasBridgeRoad.insert(nk) }
                }
                if idx > 0 {
                    let bPrev = bearingDegrees(from: c, to: road.coordinates[idx - 1])
                    nodeBearingsAndHalfW[nk, default: []].append((road.id, effGrade, bPrev, halfW, road.isMajor))
                }
                if idx < road.coordinates.count - 1 {
                    let bNext = bearingDegrees(from: c, to: road.coordinates[idx + 1])
                    nodeBearingsAndHalfW[nk, default: []].append((road.id, effGrade, bNext, halfW, road.isMajor))
                }
            }

            let first = road.coordinates[0]
            let second = road.coordinates[1]
            let startKey = gridKey(for: first)
            let startAwayB = bearingDegrees(from: first, to: second)
            outgoingByNode[startKey, default: []].append(
                OutgoingEdge(way: road, outgoingBearingDeg: startAwayB)
            )
            incidentByNode[startKey, default: []].append(
                IncidentWayEnd(way: road, awayBearingDeg: startAwayB, nominalWidthM: nomW, nominalLanes: totalLanes)
            )

            let last = road.coordinates[road.coordinates.count - 1]
            let prev = road.coordinates[road.coordinates.count - 2]
            let endKey = gridKey(for: last)
            let endAwayB = bearingDegrees(from: last, to: prev)
            incidentByNode[endKey, default: []].append(
                IncidentWayEnd(way: road, awayBearingDeg: endAwayB, nominalWidthM: nomW, nominalLanes: totalLanes)
            )

            if !road.isOneWay {
                outgoingByNode[endKey, default: []].append(
                    OutgoingEdge(way: road, outgoingBearingDeg: endAwayB)
                )
            }
        }

        // Compute True Cross-Junction Clearing Radius `R_junc` for every multi-road junction node (endpoints + mid-way cross-streets!)
        // Straight degree-2 road continuations get `nil` (`0m` cut -> unbroken lines!), while real cross/fork junctions get exact physical clearance!
        var junctionInfoByNode: [NodeGridKey: (radiusM: Double, isMajor: Bool)] = [:]
        for (nk, arms) in nodeBearingsAndHalfW {
            let distinctRoadIds = Set(arms.map { $0.roadId })
            guard distinctRoadIds.count >= 2 || arms.count >= 3 else { continue }
            var hasCrossBranch = false
            var maxHalfW = 1.8
            var anyMajor = false
            var minCrossSin = 1.0
            for i in 0..<arms.count {
                if arms[i].halfW > maxHalfW { maxHalfW = arms[i].halfW }
                if arms[i].isMajor { anyMajor = true }
                for j in (i + 1)..<arms.count where arms[i].layer == arms[j].layer {
                    let diff = smallestAngleDiff(arms[i].awayBearing, arms[j].awayBearing)
                    // If two arms are NOT simply a straight 180° through-line (nor duplicate 0°), it's a real branching/crossing junction!
                    if diff >= 17.0 && diff <= 163.0 {
                        hasCrossBranch = true
                        let sVal = abs(sin(diff * .pi / 180.0))
                        if sVal > 0.25 && sVal < minCrossSin {
                            minCrossSin = sVal
                        }
                    }
                }
            }
            if hasCrossBranch {
                let clearR = min(21.0, max(maxHalfW + 1.8, (maxHalfW / max(0.52, minCrossSin)) + 1.6))
                junctionInfoByNode[nk] = (clearR, anyMajor || arms.count >= 4)
            }
        }

        // Pre-index marked pedestrian crossings per road so lane dividers NEVER slice through zebra crosswalks
        var crossingArcsByRoadId: [Int64: [Double]] = [:]
        for f in features where f.kind == .crossing {
            let cosLat = max(0.2, cos(f.latitude * .pi / 180.0))
            var bestRoadId: Int64? = nil
            var bestArcS: Double = 0
            var bestD = 6.2
            for r in roads where !r.isBridge && !r.isTunnel && r.layer == 0 && !r.isRoundabout && r.lanes >= 2 {
                let hw = r.highwayType
                if hw == "motorway" || hw == "trunk" || hw.hasSuffix("_link") || hw == "service" { continue }
                var walked = 0.0
                for i in 0..<(r.coordinates.count - 1) {
                    let a = r.coordinates[i], b = r.coordinates[i + 1]
                    let ax = (a.longitude - f.longitude) * 111320.0 * cosLat
                    let ay = (a.latitude - f.latitude) * 111320.0
                    let bx = (b.longitude - f.longitude) * 111320.0 * cosLat
                    let by = (b.latitude - f.latitude) * 111320.0
                    let dx = bx - ax, dy = by - ay
                    let len2 = dx * dx + dy * dy
                    if len2 < 1e-4 { continue }
                    let segLen = sqrt(len2)
                    let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                    let d = hypot(ax + t * dx, ay + t * dy)
                    if d < bestD {
                        bestD = d
                        bestRoadId = r.id
                        bestArcS = walked + t * segLen
                    }
                    walked += segLen
                }
            }
            if let hitId = bestRoadId {
                crossingArcsByRoadId[hitId, default: []].append(bestArcS)
            }
        }

        var roadSurfaces: [PrecomputedRoadSurface] = []
        var laneDividers: [PrecomputedLaneDivider] = []
        var laneArrows: [PrecomputedLaneArrow] = []
        var laneCenterlines: [PrecomputedLaneCenterline] = []
        var stopBars: [PrecomputedStopBar] = []
        var goreChevrons: [PrecomputedGoreChevron] = []
        var mapSigns: [PrecomputedMapSign] = []
        var roadLabels: [PrecomputedRoadLabel] = []
        var mapGantries: [PrecomputedMapGantry] = []

        var placedLabelCoords: [OsmCoord] = []
        var placedSignCoords: [OsmCoord] = []
        var placedGantryCoords: [OsmCoord] = []
        var placedGoreKeys = Set<String>()
        var placedRoundaboutSignKeys = Set<String>()

        func tryAddMapSign(id: String, at coord: OsmCoord, kind: MapVnSignKind, priority: Int, layer: Int, isBridge: Bool, minSpacingM: Double = 44.0) {
            let tooClose = placedSignCoords.contains { approxMeters(from: $0, to: coord) < minSpacingM }
            guard !tooClose else { return }
            placedSignCoords.append(coord)
            mapSigns.append(PrecomputedMapSign(
                id: id,
                coordinate: coord,
                kind: kind,
                priority: priority,
                layer: layer,
                isBridge: isBridge
            ))
        }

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

            let isElevated = road.isBridge || road.layer > 0
            let startTouchesBridgeRamp = isElevated ? nodeHasGroundRoad.contains(startKey) : nodeHasBridgeRoad.contains(startKey)
            let endTouchesBridgeRamp = isElevated ? nodeHasGroundRoad.contains(endKey) : nodeHasBridgeRoad.contains(endKey)

            if road.isTunnel || road.layer < 0 {
                roadSurfaces.append(PrecomputedRoadSurface(
                    roadId: road.id,
                    coordinates: road.coordinates,
                    startWidthM: roadWidthM,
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
                    startRoundCapRadiusM: 0.0,
                    endRoundCapRadiusM: 0.0,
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
            let startAwayBearing = bearingDegrees(from: firstCoord, to: road.coordinates[1])
            let startUpstreamAwayTarget = (startAwayBearing + 180.0).truncatingRemainder(dividingBy: 360.0)
            let approachBearing = bearingDegrees(
                from: road.coordinates[road.coordinates.count - 2],
                to: lastCoord
            )

            // Bidirectional Width Matching across continuations & bridge ramps (eliminates ALL rectangular steps & white U-rings!)
            let incidentsAtStart = (incidentByNode[startKey] ?? []).filter { $0.way.id != road.id && !$0.way.isTunnel }
            let incidentsAtEnd = (incidentByNode[endKey] ?? []).filter { $0.way.id != road.id && !$0.way.isTunnel }

            var bestStartAligned: IncidentWayEnd? = nil
            var bestStartDiff = 32.0
            for inc in incidentsAtStart where abs(inc.way.layer - road.layer) <= 1 {
                let d = smallestAngleDiff(inc.awayBearingDeg, startUpstreamAwayTarget)
                if d < bestStartDiff {
                    bestStartDiff = d
                    bestStartAligned = inc
                }
            }

            var bestEndAligned: IncidentWayEnd? = nil
            var bestEndDiff = 32.0
            for inc in incidentsAtEnd where abs(inc.way.layer - road.layer) <= 1 {
                let d = smallestAngleDiff(inc.awayBearingDeg, approachBearing)
                if d < bestEndDiff {
                    bestEndDiff = d
                    bestEndAligned = inc
                }
            }

            // Keep road corridor width strictly constant & locked along its length;
            // ONLY taper at strict degree-2 straight continuations where lane count genuinely drops (never pinch at intersections!)
            let startRoadWidthM: Double
            let startTotalLanes: Int
            if let up = bestStartAligned, up.nominalWidthM < roadWidthM - 0.12, startDegree == 2, !startTouchesBridgeRamp, totalLenM >= 22.0, up.way.isOneWay == road.isOneWay {
                startRoadWidthM = up.nominalWidthM
                startTotalLanes = up.nominalLanes
            } else {
                startRoadWidthM = roadWidthM
                startTotalLanes = totalLanes
            }

            let endRoadWidthM: Double
            let endTotalLanes: Int
            if let dn = bestEndAligned, dn.nominalWidthM < roadWidthM - 0.12, endDegree == 2, !endTouchesBridgeRamp, totalLenM >= 22.0, dn.way.isOneWay == road.isOneWay {
                endRoadWidthM = dn.nominalWidthM
                endTotalLanes = dn.nominalLanes
            } else {
                endRoadWidthM = roadWidthM
                endTotalLanes = totalLanes
            }

            let hasStartTaper = abs(startRoadWidthM - roadWidthM) > 0.08
            let hasEndTaper = abs(endRoadWidthM - roadWidthM) > 0.08
            let hasAnyTaper = hasStartTaper || hasEndTaper

            let startHalfW = startRoadWidthM * 0.5
            let midHalfW = roadWidthM * 0.5
            let endHalfW = endRoadWidthM * 0.5

            // Extend ground road 1.5m under elevated bridge ramp nose so zero hairline gap ever appears
            var surfaceCoords = road.coordinates
            if !isElevated && startTouchesBridgeRamp && surfaceCoords.count >= 2 {
                let ext = offsetSinglePointMeters(surfaceCoords[0], bearingDeg: startUpstreamAwayTarget, distM: 1.5)
                surfaceCoords[0] = ext
            }
            if !isElevated && endTouchesBridgeRamp && surfaceCoords.count >= 2 {
                let ext = offsetSinglePointMeters(surfaceCoords[surfaceCoords.count - 1], bearingDeg: approachBearing, distM: 1.5)
                surfaceCoords[surfaceCoords.count - 1] = ext
            }

            let taperAsphaltQuads: [OsmCoord]
            let taperCasingQuads: [OsmCoord]
            if hasAnyTaper {
                let leftAsphalt = applyBidirectionalTaperTransition(
                    surfaceCoords,
                    startOffsetM: -startHalfW,
                    midOffsetM: -midHalfW,
                    endOffsetM: -endHalfW,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let rightAsphalt = applyBidirectionalTaperTransition(
                    surfaceCoords,
                    startOffsetM: startHalfW,
                    midOffsetM: midHalfW,
                    endOffsetM: endHalfW,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                taperAsphaltQuads = Self.buildQuadStrip(left: leftAsphalt, right: rightAsphalt)

                let curbM = Self.outerCurbMarginM
                let leftCasing = applyBidirectionalTaperTransition(
                    surfaceCoords,
                    startOffsetM: -(startHalfW + curbM),
                    midOffsetM: -(midHalfW + curbM),
                    endOffsetM: -(endHalfW + curbM),
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                let rightCasing = applyBidirectionalTaperTransition(
                    surfaceCoords,
                    startOffsetM: startHalfW + curbM,
                    midOffsetM: midHalfW + curbM,
                    endOffsetM: endHalfW + curbM,
                    taperLengthM: Self.taperLengthM,
                    refLat: refLat
                )
                taperCasingQuads = Self.buildQuadStrip(left: leftCasing, right: rightCasing)
            } else {
                taperAsphaltQuads = []
                taperCasingQuads = []
            }

            // Explicit join disk radii:
            // - 0.0 on elevated bridges and at any ground<->bridge transition (prevents white U-shaped semi-circle across carriageway!)
            // - Clamped to matched end width at ground intersections/bends so joins weld smoothly without bulging past narrower neighbors!
            let startCapR: Double
            if isElevated || startTouchesBridgeRamp || !startIsIntersection {
                startCapR = 0.0
            } else if startDegree == 2, let up = bestStartAligned {
                startCapR = min(startHalfW, up.nominalWidthM * 0.5)
            } else {
                startCapR = startHalfW
            }

            let endCapR: Double
            if isElevated || endTouchesBridgeRamp || !endIsIntersection {
                endCapR = 0.0
            } else if endDegree == 2, let dn = bestEndAligned {
                endCapR = min(endHalfW, dn.nominalWidthM * 0.5)
            } else {
                endCapR = endHalfW
            }

            roadSurfaces.append(PrecomputedRoadSurface(
                roadId: road.id,
                coordinates: surfaceCoords,
                startWidthM: startRoadWidthM,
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
                flatStartCap: startCapR <= 0.01,
                flatEndCap: endCapR <= 0.01,
                startRoundCapRadiusM: startCapR,
                endRoundCapRadiusM: endCapR,
                name: road.name
            ))

            // Elevated Bridge Parapets: trim back 10.5m from any shared ground-merge ramp node
            // so white bridge curb lines NEVER slice diagonally across slip-road merge lanes!
            if isElevated {
                let parapetTrimStart = startTouchesBridgeRamp ? min(10.5, totalLenM * 0.32) : 0.0
                let parapetTrimEnd = endTouchesBridgeRamp ? min(10.5, totalLenM * 0.32) : 0.0
                let parapetBase = trimPolylineMeters(road.coordinates, trimStartM: parapetTrimStart, trimEndM: parapetTrimEnd)
                if parapetBase.count >= 2 {
                    let leftParapet = applyBidirectionalTaperTransition(
                        parapetBase,
                        startOffsetM: -startHalfW + 0.16,
                        midOffsetM: -midHalfW + 0.16,
                        endOffsetM: -endHalfW + 0.16,
                        taperLengthM: Self.taperLengthM,
                        refLat: refLat
                    )
                    let rightParapet = applyBidirectionalTaperTransition(
                        parapetBase,
                        startOffsetM: startHalfW - 0.16,
                        midOffsetM: midHalfW - 0.16,
                        endOffsetM: endHalfW - 0.16,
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
            }

            let outgoingAtEnd = (outgoingByNode[endKey] ?? []).filter { $0.way.id != road.id }
            let isMajorApproachJunction = (junctionInfoByNode[endKey] != nil) && (outgoingAtEnd.count >= 2 || !road.turnLanes.isEmpty) && !road.isRoundabout

            // 3. Exact Non-Overlapping Internal Lane Dividers (Clips ALL endpoint + mid-way cross-junctions & crosswalks!)
            var cutIntervals: [(Double, Double)] = []
            var junctionStopsAlongWay: [(arcS: Double, clearR: Double, isMajor: Bool)] = []
            var walkedArc = 0.0
            for vIdx in 0..<road.coordinates.count {
                if vIdx > 0 {
                    walkedArc += approxMeters(from: road.coordinates[vIdx - 1], to: road.coordinates[vIdx])
                }
                let vKey = gridKey(for: road.coordinates[vIdx])
                if let jInfo = junctionInfoByNode[vKey] {
                    cutIntervals.append((walkedArc - jInfo.radiusM, walkedArc + jInfo.radiusM))
                    if walkedArc >= jInfo.radiusM + 14.0 {
                        junctionStopsAlongWay.append((walkedArc, jInfo.radiusM, jInfo.isMajor))
                    }
                }
            }
            if let cwArcs = crossingArcsByRoadId[road.id] {
                for cwS in cwArcs {
                    cutIntervals.append((cwS - 2.6, cwS + 2.6))
                }
            }

            let validArcSpans = subtractArcIntervals(totalLen: totalLenM, cuts: cutIntervals)
            let startLaneW = Self.effectiveLaneWidth(for: road, totalLanes: startTotalLanes)
            let endLaneW = Self.effectiveLaneWidth(for: road, totalLanes: endTotalLanes)

            if !validArcSpans.isEmpty && totalLanes >= 2 {
                func appendDisjointDashedAndSolid(fullOffsetLine: [OsmCoord], dashKind: LaneDividerKind, solidKind: LaneDividerKind, allowSolidApproach: Bool) {
                    let subLines = extractSubPolylines(from: fullOffsetLine, intervals: validArcSpans)
                    for (spanIdx, spanBounds) in validArcSpans.enumerated() where spanIdx < subLines.count {
                        let piece = subLines[spanIdx]
                        let spanLen = spanBounds.1 - spanBounds.0
                        guard piece.count >= 2, spanLen >= 2.0 else { continue }

                        // Check if `spanBounds.1` stops right in front of a major cross-junction -> crisp non-overlapping solid channelization tail!
                        let approachesMajorJunction = allowSolidApproach && !road.isRoundabout && junctionStopsAlongWay.contains {
                            $0.isMajor && abs(($0.arcS - $0.clearR) - spanBounds.1) <= 1.5
                        }
                        if approachesMajorJunction && spanLen >= 22.0 {
                            let solidLen = min(14.5, spanLen * 0.36)
                            let dashPart = trimPolylineMeters(piece, trimStartM: 0.0, trimEndM: solidLen)
                            let solidPart = trimPolylineMeters(piece, trimStartM: max(0.0, spanLen - solidLen), trimEndM: 0.0)
                            if dashPart.count >= 2 {
                                laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: dashPart, kind: dashKind, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                            }
                            if solidPart.count >= 2 {
                                laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: solidPart, kind: solidKind, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                            }
                        } else {
                            laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: piece, kind: dashKind, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                        }
                    }
                }

                if road.isOneWay {
                    for k in 1..<totalLanes {
                        let r = Double(k) / Double(totalLanes)
                        let sOff = (-Double(startTotalLanes) * 0.5 + r * Double(startTotalLanes)) * startLaneW
                        let mOff = (-Double(totalLanes) * 0.5 + Double(k)) * laneW
                        let eOff = (-Double(endTotalLanes) * 0.5 + r * Double(endTotalLanes)) * endLaneW
                        let fullDiv = applyBidirectionalTaperTransition(
                            road.coordinates,
                            startOffsetM: sOff,
                            midOffsetM: mOff,
                            endOffsetM: eOff,
                            taperLengthM: Self.taperLengthM,
                            refLat: refLat
                        )
                        appendDisjointDashedAndSolid(fullOffsetLine: fullDiv, dashKind: .dashedWhite, solidKind: .solidWhite, allowSolidApproach: true)
                    }
                } else if totalLanes == 2 {
                    appendDisjointDashedAndSolid(fullOffsetLine: road.coordinates, dashKind: .dashedYellow, solidKind: .centerDoubleYellow, allowSolidApproach: road.isMajor)
                } else {
                    let sepM = 0.22
                    let yellowLeft = offsetPolylineMeters(road.coordinates, offsetM: -sepM, refLat: refLat)
                    let yellowRight = offsetPolylineMeters(road.coordinates, offsetM: sepM, refLat: refLat)
                    for piece in extractSubPolylines(from: yellowLeft, intervals: validArcSpans) {
                        laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: piece, kind: .centerDoubleYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                    }
                    for piece in extractSubPolylines(from: yellowRight, intervals: validArcSpans) {
                        laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: piece, kind: .centerDoubleYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                    }

                    let halfLanes = max(1, totalLanes / 2)
                    let startHalfLanes = max(1, startTotalLanes / 2)
                    let endHalfLanes = max(1, endTotalLanes / 2)
                    if halfLanes >= 2 {
                        for k in 1..<halfLanes {
                            let sD = Double(k) * (Double(startHalfLanes) / Double(halfLanes)) * startLaneW
                            let mD = Double(k) * laneW
                            let eD = Double(k) * (Double(endHalfLanes) / Double(halfLanes)) * endLaneW
                            let rightDiv = applyBidirectionalTaperTransition(road.coordinates, startOffsetM: sD, midOffsetM: mD, endOffsetM: eD, taperLengthM: Self.taperLengthM, refLat: refLat)
                            let leftDiv = applyBidirectionalTaperTransition(road.coordinates, startOffsetM: -sD, midOffsetM: -mD, endOffsetM: -eD, taperLengthM: Self.taperLengthM, refLat: refLat)
                            appendDisjointDashedAndSolid(fullOffsetLine: rightDiv, dashKind: .dashedWhite, solidKind: .solidWhite, allowSolidApproach: true)
                            appendDisjointDashedAndSolid(fullOffsetLine: leftDiv, dashKind: .dashedWhite, solidKind: .solidWhite, allowSolidApproach: false)
                        }
                    }
                }
            }

            // 3B. Crisp Pre-Intersection Stop Bars aligned precisely at the cleared junction boundary (`arcS - clearR - 0.35m`)!
            if road.isMajor && totalLanes >= 2 && !road.isRoundabout {
                for jStop in junctionStopsAlongWay where jStop.isMajor {
                    let stopDistM = jStop.arcS - jStop.clearR - 0.35
                    guard stopDistM >= 6.0 && stopDistM <= totalLenM - 1.5 else { continue }
                    if let stopSample = samplePolylineMeters(road.coordinates, atDistanceM: stopDistM) {
                        let perpRightB = (stopSample.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0)
                        let leftStopM = road.isOneWay ? (-midHalfW + 0.32) : 0.32
                        let rightStopM = midHalfW - 0.32
                        let sbA = offsetSinglePointMeters(stopSample.coord, bearingDeg: perpRightB, distM: leftStopM)
                        let sbB = offsetSinglePointMeters(stopSample.coord, bearingDeg: perpRightB, distM: rightStopM)
                        stopBars.append(PrecomputedStopBar(
                            roadId: road.id,
                            startCoord: sbA,
                            endCoord: sbB,
                            layer: road.layer,
                            isBridge: road.isBridge
                        ))
                    }
                }
            }

            // Disable synthesized Y-Bifurcation Gore Islands so forks never grow extra protruding triangles
            if false && road.isOneWay && outgoingAtEnd.count >= 2 {
                let sortedOut = outgoingAtEnd.sorted {
                    signedAngleDelta(from: approachBearing, to: $0.outgoingBearingDeg) < signedAngleDelta(from: approachBearing, to: $1.outgoingBearingDeg)
                }
                for pairIdx in 0..<(sortedOut.count - 1) {
                    let branchL = sortedOut[pairIdx]
                    let branchR = sortedOut[pairIdx + 1]
                    let gapDeg = signedAngleDelta(from: branchL.outgoingBearingDeg, to: branchR.outgoingBearingDeg)
                    if gapDeg >= 10.0 && gapDeg <= 44.0 {
                        let gKey = "\(endKey.latQ)_\(endKey.lonQ)_\(pairIdx)"
                        if placedGoreKeys.insert(gKey).inserted {
                            let wL = Double(max(1, branchL.way.lanes)) * Self.effectiveLaneWidth(for: branchL.way, totalLanes: branchL.way.lanes) * 0.5
                            let wR = Double(max(1, branchR.way.lanes)) * Self.effectiveLaneWidth(for: branchR.way, totalLanes: branchR.way.lanes) * 0.5
                            let midBisector = (branchL.outgoingBearingDeg + gapDeg * 0.5 + 360.0).truncatingRemainder(dividingBy: 360.0)
                            let nosePt = offsetSinglePointMeters(lastCoord, bearingDeg: midBisector, distM: 4.5)
                            let leftArmPt = offsetSinglePointMeters(
                                offsetSinglePointMeters(lastCoord, bearingDeg: branchL.outgoingBearingDeg, distM: 14.5),
                                bearingDeg: (branchL.outgoingBearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0),
                                distM: wL + 0.15
                            )
                            let rightArmPt = offsetSinglePointMeters(
                                offsetSinglePointMeters(lastCoord, bearingDeg: branchR.outgoingBearingDeg, distM: 14.5),
                                bearingDeg: (branchR.outgoingBearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0),
                                distM: wR + 0.15
                            )
                            var chevrons: [[OsmCoord]] = []
                            for step in 1...3 {
                                let f = Double(step) / 3.6
                                let cMid = OsmCoord(
                                    latitude: nosePt.latitude + ((leftArmPt.latitude + rightArmPt.latitude) * 0.5 - nosePt.latitude) * (f * 0.82),
                                    longitude: nosePt.longitude + ((leftArmPt.longitude + rightArmPt.longitude) * 0.5 - nosePt.longitude) * (f * 0.82)
                                )
                                let cL = OsmCoord(
                                    latitude: nosePt.latitude + (leftArmPt.latitude - nosePt.latitude) * f,
                                    longitude: nosePt.longitude + (leftArmPt.longitude - nosePt.longitude) * f
                                )
                                let cR = OsmCoord(
                                    latitude: nosePt.latitude + (rightArmPt.latitude - nosePt.latitude) * f,
                                    longitude: nosePt.longitude + (rightArmPt.longitude - nosePt.longitude) * f
                                )
                                chevrons.append([cL, cMid, cR])
                            }
                            goreChevrons.append(PrecomputedGoreChevron(
                                id: gKey,
                                boundaryCoords: [leftArmPt, nosePt, rightArmPt],
                                chevronStrokes: chevrons,
                                layer: max(road.layer, max(branchL.way.layer, branchR.way.layer)),
                                isBridge: road.isBridge || branchL.way.isBridge || branchR.way.isBridge
                            ))
                        }
                    }
                }
            }

            // 4. Automatic `turn:lanes` Inference & Lane Centerlines
            let forwardLanes = road.isOneWay ? totalLanes : max(1, totalLanes / 2)
            let inferredTokens = inferTurnLanesIfMissing(
                for: road,
                at: lastCoord,
                outgoingWays: outgoingAtEnd.map { ($0.way, $0.outgoingBearingDeg) }
            )

            for k in 0..<forwardLanes {
                let sOff: Double
                let mOff: Double
                let eOff: Double
                if road.isOneWay {
                    let ratio = (Double(k) + 0.5) / Double(totalLanes)
                    sOff = (-Double(startTotalLanes) * 0.5 + ratio * Double(startTotalLanes)) * startLaneW
                    mOff = (-Double(totalLanes) * 0.5 + Double(k) + 0.5) * laneW
                    eOff = (-Double(endTotalLanes) * 0.5 + ratio * Double(endTotalLanes)) * endLaneW
                } else if totalLanes == 1 {
                    sOff = 0.0; mOff = 0.0; eOff = 0.0
                } else {
                    sOff = (Double(k) + 0.5) * (Double(max(1, startTotalLanes / 2)) / Double(forwardLanes)) * startLaneW
                    mOff = (Double(k) + 0.5) * laneW
                    eOff = (Double(k) + 0.5) * (Double(max(1, endTotalLanes / 2)) / Double(forwardLanes)) * endLaneW
                }
                let centerCoords = applyBidirectionalTaperTransition(
                    road.coordinates,
                    startOffsetM: sOff,
                    midOffsetM: mOff,
                    endOffsetM: eOff,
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
                    let revCoords = Array(offsetPolylineMeters(road.coordinates, offsetM: -mOff, refLat: refLat).reversed())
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

            // Disable invented Intersection Guide Arcs so intersections stay clean & true to real map geometry
            if false && isMajorApproachJunction && forwardLanes >= 2 && road.isMajor && totalLenM >= 25.0 {
                if let leftTurnEdge = outgoingAtEnd.first(where: {
                    let d = signedAngleDelta(from: approachBearing, to: $0.outgoingBearingDeg)
                    return d <= -48.0 && d >= -125.0 && $0.way.isMajor
                }), let lane0 = laneCenterlines.first(where: { $0.roadId == road.id && $0.laneIndex == 0 }),
                   let startSample = samplePolylineMeters(lane0.coordinates, atDistanceM: max(2.0, polylineLengthMeters(lane0.coordinates) - 6.0)) {
                    let targetW = Double(max(1, leftTurnEdge.way.lanes)) * Self.effectiveLaneWidth(for: leftTurnEdge.way, totalLanes: leftTurnEdge.way.lanes)
                    let recvOff = leftTurnEdge.way.isOneWay ? (-targetW * 0.5 + 1.5) : 1.5
                    let endBase = offsetSinglePointMeters(lastCoord, bearingDeg: leftTurnEdge.outgoingBearingDeg, distM: 8.5)
                    let endPt = offsetSinglePointMeters(endBase, bearingDeg: (leftTurnEdge.outgoingBearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: recvOff)
                    let arcPts = buildHermiteArc(from: startSample.coord, bearingInDeg: startSample.bearingDeg, to: endPt, bearingOutDeg: leftTurnEdge.outgoingBearingDeg, steps: 7)
                    if arcPts.count >= 3 {
                        laneDividers.append(PrecomputedLaneDivider(
                            roadId: road.id,
                            coordinates: arcPts,
                            kind: .intersectionGuideArc,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            isTunnel: false
                        ))
                    }
                }
            }

            // 5. Place Tidy, Well-Spaced Painted Lane Direction Arrows (1 clean row before major multi-lane intersections!)
            let hasMultiBranchJunction = outgoingAtEnd.count >= 2 || !road.turnLanes.isEmpty
            let shouldPlaceArrows = hasMultiBranchJunction && (road.isMajor || forwardLanes >= 2) && totalLenM >= 28.0 && !road.isRoundabout
            if shouldPlaceArrows {
                let firstBackM = min(26.0, max(15.0, totalLenM * 0.28))
                let rowDistances = [max(9.0, totalLenM - firstBackM)]
                for distAlongM in rowDistances {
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
            }

            // 6. Dual-Side 3D Standing QCVN Signposts & 3D Space-Truss Overhead Gantries (`ở 2 bên làn đường xe chạy`)!
            let sideSignOffsetM = midHalfW + 1.55

            // 6A. R.303 Roundabout Sign (`Vòng xuyến` planted on right entrance curb)
            if road.isRoundabout {
                let rKey = "\(startKey.latQ / 12)_\(startKey.lonQ / 12)"
                if placedRoundaboutSignKeys.insert(rKey).inserted,
                   let sp = samplePolylineMeters(road.coordinates, atDistanceM: min(8.0, totalLenM * 0.35)) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "r303_\(road.id)", at: signPt, kind: .roundabout, priority: 3, layer: road.layer, isBridge: road.isBridge, minSpacingM: 42.0)
                }
            }

            // 6B. P.127 Speed Limit Signpost planted on RIGHT curb (+ companion LEFT curb signpost on wide one-way boulevards!)
            let resolvedSpeed: Int? = road.maxspeedKmh ?? (road.isMajor ? Self.inferredVietnamSpeedKmh(for: road) : nil)
            if let spd = resolvedSpeed, totalLenM >= 60.0, !road.isRoundabout {
                let dSpd = min(26.0, totalLenM * 0.30)
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: dSpd) {
                    let rightPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(
                        id: "p127_r_\(road.id)",
                        at: rightPt,
                        kind: .speedLimit(spd),
                        priority: 3,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: road.isMajor ? 115.0 : 165.0
                    )
                    if road.isOneWay && forwardLanes >= 3 {
                        let leftPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(
                            id: "p127_l_\(road.id)",
                            at: leftPt,
                            kind: .speedLimit(spd),
                            priority: 2,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            minSpacingM: 125.0
                        )
                    }
                }
            }

            // 6B-Gantry: 3D Space-Truss Overhead Gantry (`Giá long môn 3D` planted with twin steel columns on BOTH sides of major avenues/expressways!)
            let isExpresswayGantry = (road.highwayType == "motorway" || road.highwayType == "trunk")
            if (isExpresswayGantry || (road.isMajor && forwardLanes >= 3)) && totalLenM >= 82.0 && !road.isRoundabout {
                let gDist = max(24.0, min(totalLenM - 24.0, totalLenM * 0.62))
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: gDist) {
                    let tooCloseGantry = placedGantryCoords.contains { approxMeters(from: $0, to: sp.coord) < 210.0 }
                    let nearJunction = junctionStopsAlongWay.contains { abs($0.arcS - gDist) < ($0.clearR + 8.0) }
                    if !tooCloseGantry && !nearJunction {
                        placedGantryCoords.append(sp.coord)
                        let footOffsetM = midHalfW + 1.25
                        let leftFoot = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: footOffsetM)
                        let rightFoot = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: footOffsetM)
                        mapGantries.append(PrecomputedMapGantry(
                            id: "gantry_\(road.id)",
                            leftFootCoord: leftFoot,
                            rightFootCoord: rightFoot,
                            headingDeg: sp.bearingDeg,
                            laneCount: forwardLanes,
                            turnTokens: inferredTokens,
                            roadName: road.name,
                            speedLimitKmh: resolvedSpeed ?? 60,
                            isExpresswayGreen: isExpresswayGantry,
                            hasCamera: false,
                            layer: road.layer
                        ))
                    }
                }
            }

            // 6C. P.104 No Motorbikes on Expressways/Flyovers OR R.412 Lane Allocation on Major Boulevards
            if (road.noMotorbike || road.noCar) && totalLenM >= 45.0 {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: min(18.0, totalLenM * 0.25)) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(
                        id: "access_\(road.id)",
                        at: signPt,
                        kind: road.noMotorbike ? .noMoto : .noCars,
                        priority: 3,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: 110.0
                    )
                }
            }

            // 6D. Suppress guessed P.102 No Entry
            if false && road.isOneWay && !road.isRoundabout && endDegree >= 3 && road.isMajor && totalLenM >= 36.0 {
                let hasOpposingOneWayBlocked = incidentsAtEnd.contains { !$0.way.isOneWay || $0.way.id != road.id }
                if hasOpposingOneWayBlocked, let sp = samplePolylineMeters(road.coordinates, atDistanceM: max(4.0, totalLenM - 7.5)) {
                    let leftSidePt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "p102_\(road.id)", at: leftSidePt, kind: .noEntry, priority: 2, layer: road.layer, isBridge: road.isBridge, minSpacingM: 85.0)
                }
            }

            // 6E. R.412 Lane Allocation (`Phân làn Ô tô / Xe máy`) & P.130 No Stopping (`Cấm dừng đỗ`) on multi-lane boulevards
            if forwardLanes >= 3 && road.isMajor && totalLenM >= 85.0 && !road.noMotorbike {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: totalLenM * 0.48) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "r412_\(road.id)", at: signPt, kind: .laneAllocation, priority: 2, layer: road.layer, isBridge: road.isBridge, minSpacingM: 120.0)
                }
            } else if (road.highwayType == "primary" || road.highwayType == "secondary") && totalLenM >= 110.0 {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: totalLenM * 0.56) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "p130_\(road.id)", at: signPt, kind: .noStopping, priority: 1, layer: road.layer, isBridge: road.isBridge, minSpacingM: 130.0)
                }
            }

            // 6F. Suppress guessed turn/U-turn bans
            if false && endDegree >= 3 && road.isMajor && totalLenM >= 40.0 && !road.isRoundabout {
                // Check if an incident 1-way road enters `endKey` from left or right (meaning turning into it is prohibited!)
                var forbiddenLeft = false
                var forbiddenRight = false
                for inc in incidentsAtEnd where inc.way.isOneWay && !outgoingAtEnd.contains(where: { $0.way.id == inc.way.id }) {
                    let delta = signedAngleDelta(from: approachBearing, to: inc.awayBearingDeg)
                    if delta <= -40.0 && delta >= -140.0 { forbiddenLeft = true }
                    if delta >= 40.0 && delta <= 140.0 { forbiddenRight = true }
                }
                if (forbiddenLeft || forbiddenRight), let sp = samplePolylineMeters(road.coordinates, atDistanceM: max(6.0, totalLenM - 16.0)) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(
                        id: "turnban_\(road.id)",
                        at: signPt,
                        kind: forbiddenLeft ? .noLeftTurn : .noRightTurn,
                        priority: 2,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: 65.0
                    )
                } else if road.isOneWay && forwardLanes >= 2 && isMajorApproachJunction,
                          !inferredTokens[0].contains("reverse"),
                          let sp = samplePolylineMeters(road.coordinates, atDistanceM: max(6.0, totalLenM - 19.0)) {
                    if abs(road.id) % 3 == 0 {
                        let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(id: "p124_\(road.id)", at: signPt, kind: .noUTurn, priority: 1, layer: road.layer, isBridge: road.isBridge, minSpacingM: 115.0)
                    }
                }
            }

            // 6G. Suppress guessed curve triangles
            if false && road.coordinates.count >= 4 && totalLenM >= 55.0 && !road.isRoundabout {
                for ci in 1..<(road.coordinates.count - 2) {
                    let b1 = bearingDegrees(from: road.coordinates[ci - 1], to: road.coordinates[ci])
                    let b2 = bearingDegrees(from: road.coordinates[ci], to: road.coordinates[ci + 1])
                    let bend = signedAngleDelta(from: b1, to: b2)
                    if abs(bend) >= 44.0 {
                        let signPt = offsetSinglePointMeters(road.coordinates[ci], bearingDeg: (b1 + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(
                            id: "w201_\(road.id)_\(ci)",
                            at: signPt,
                            kind: bend < 0 ? .sharpCurveLeft : .sharpCurveRight,
                            priority: 2,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            minSpacingM: 90.0
                        )
                        break
                    }
                }
            }

            // 7. Spaced Road Name Labels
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

        // 8. Pre-snap Verified Marked Zebra Crosswalks & 3D Traffic Signals (Eliminates unrealistic crosswalk spam!)
        let roadById = Dictionary(uniqueKeysWithValues: roads.map { ($0.id, $0) })
        var crosswalks: [PrecomputedCrosswalk] = []
        var placedZebraCoords: [OsmCoord] = []
        var placedSignalCoords: [OsmCoord] = []
        for f in features {
            let fCoord = OsmCoord(latitude: f.latitude, longitude: f.longitude)
            switch f.kind {
            case .speedCamera:
                tryAddMapSign(id: "cam_\(f.id)", at: fCoord, kind: .speedCamera(f.maxspeedKmh), priority: 3, layer: 0, isBridge: false, minSpacingM: 45.0)
                continue
            case .redLightCamera:
                tryAddMapSign(id: "rlcam_\(f.id)", at: fCoord, kind: .redLightCamera, priority: 3, layer: 0, isBridge: false, minSpacingM: 45.0)
                continue
            case .stopSign, .giveWay, .miniRoundabout, .speedBump:
                continue
            case .crossing, .trafficSignal:
                break
            }

            let cosLat = max(0.2, cos(f.latitude * .pi / 180.0))
            var bestDistM = (f.kind == .crossing) ? 6.5 : 10.5
            var bestMatch: PrecomputedCrosswalk? = nil

            for surf in roadSurfaces where !surf.isTunnel && !surf.isBridge && surf.layer == 0 && surf.coordinates.count >= 2 && surf.lanes >= 2 {
                if let srcRoad = roadById[surf.roadId] {
                    if srcRoad.isRoundabout { continue }
                    let hw = srcRoad.highwayType
                    if f.kind == .crossing && (hw == "motorway" || hw == "trunk" || hw.hasSuffix("_link") || hw == "service") {
                        continue
                    }
                }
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
                    let segLenM = sqrt(len2)
                    let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                    let d = hypot(ax + t * dx, ay + t * dy)
                    if d < bestDistM {
                        bestDistM = d
                        var snapC = OsmCoord(
                            latitude: a.latitude + t * (b.latitude - a.latitude),
                            longitude: a.longitude + t * (b.longitude - a.longitude)
                        )
                        let bear = bearingDegrees(from: a, to: b)
                        // Set back crossings & traffic signals cleanly behind any intersection curb box (`R_junc + 2.8m`) so they NEVER paint crooked inside a junction!
                        let endAKey = gridKey(for: a)
                        let endBKey = gridKey(for: b)
                        let rA = junctionInfoByNode[endAKey]?.radiusM ?? 0.0
                        let rB = junctionInfoByNode[endBKey]?.radiusM ?? 0.0
                        let distFromA = t * segLenM
                        let distFromB = (1.0 - t) * segLenM
                        if rA > 0.5 && distFromA < rA + 2.6 && segLenM > rA + 5.5 {
                            snapC = offsetSinglePointMeters(a, bearingDeg: bear, distM: rA + 2.6)
                        } else if rB > 0.5 && distFromB < rB + 2.6 && segLenM > rB + 5.5 {
                            snapC = offsetSinglePointMeters(b, bearingDeg: (bear + 180.0).truncatingRemainder(dividingBy: 360.0), distM: rB + 2.6)
                        } else if f.kind == .trafficSignal && segLenM >= 14.0 {
                            let setbackM = min(segLenM * 0.35, max(7.5, surf.widthM * 0.65))
                            if t > 0.78 {
                                snapC = offsetSinglePointMeters(snapC, bearingDeg: (bear + 180.0).truncatingRemainder(dividingBy: 360.0), distM: setbackM)
                            } else if t < 0.22 {
                                snapC = offsetSinglePointMeters(snapC, bearingDeg: bear, distM: setbackM)
                            }
                        }
                        // Reject crossings on tiny stub segments wholly swallowed inside an intersection plaza
                        if !((rA > 0.5 && segLenM <= rA + 3.0) || (rB > 0.5 && segLenM <= rB + 3.0)) {
                            let dirPt = offsetSinglePointMeters(snapC, bearingDeg: bear, distM: 4.0)
                            bestMatch = PrecomputedCrosswalk(
                                id: f.id,
                                coordinate: snapC,
                                endDirCoord: dirPt,
                                tangentDeg: bear,
                                roadWidthM: surf.widthM,
                                isOneWay: surf.isOneWay,
                                isTrafficSignal: (f.kind == .trafficSignal),
                                layer: surf.layer,
                                isBridge: surf.isBridge
                            )
                        }
                    }
                }
            }

            if let hit = bestMatch {
                if hit.isTrafficSignal {
                    let tooClose = placedSignalCoords.contains { approxMeters(from: $0, to: hit.coordinate) < 62.0 }
                    if tooClose { continue }
                    placedSignalCoords.append(hit.coordinate)
                } else {
                    // Minimum 92m between painted zebra crosswalks eliminates unrealistic crosswalk clutter!
                    let tooClose = placedZebraCoords.contains { approxMeters(from: $0, to: hit.coordinate) < 92.0 }
                    if tooClose { continue }
                    placedZebraCoords.append(hit.coordinate)
                }
                crosswalks.append(hit)
            }
        }

        // 8B. Also inject Offline Vietnam Speed & Red-Light Cameras falling within this tile's roads!
        if let firstSurf = roadSurfaces.first, let c0 = firstSurf.coordinates.first {
            var minLat = c0.latitude, maxLat = c0.latitude, minLon = c0.longitude, maxLon = c0.longitude
            for s in roadSurfaces {
                for c in s.coordinates {
                    if c.latitude < minLat { minLat = c.latitude }
                    if c.latitude > maxLat { maxLat = c.latitude }
                    if c.longitude < minLon { minLon = c.longitude }
                    if c.longitude > maxLon { maxLon = c.longitude }
                }
            }
            for camNode in (VietnamOfflineCameras.nodes + UserAlertStore.shared.asCameraNodes()) {
                if camNode.latitude >= minLat - 0.002 && camNode.latitude <= maxLat + 0.002 &&
                   camNode.longitude >= minLon - 0.002 && camNode.longitude <= maxLon + 0.002 {
                    var cc = OsmCoord(latitude: camNode.latitude, longitude: camNode.longitude)
                    // Snap camera signpost cleanly onto the nearest road's right sidewalk curb (never floating in the middle of lanes!)
                    var bestCamDist = 28.0
                    for s in roadSurfaces where s.coordinates.count >= 2 && !s.isTunnel {
                        for idx in 0..<(s.coordinates.count - 1) {
                            let a = s.coordinates[idx], b = s.coordinates[idx + 1]
                            let d = approxMeters(from: cc, to: a)
                            if d < bestCamDist {
                                bestCamDist = d
                                let bear = bearingDegrees(from: a, to: b)
                                cc = offsetSinglePointMeters(a, bearingDeg: (bear + 90.0).truncatingRemainder(dividingBy: 360.0), distM: s.widthM * 0.5 + 1.55)
                            }
                        }
                    }
                    let kind: MapVnSignKind = camNode.isRedLightCamera && !camNode.isSpeedCamera
                        ? .redLightCamera
                        : .speedCamera(camNode.maxspeed)
                    tryAddMapSign(id: "vnoffcam_\(camNode.id)", at: cc, kind: kind, priority: 3, layer: 0, isBridge: false, minSpacingM: 42.0)
                }
            }
        }

        // 9. Compile Full-Map 3D Buildings, Rivers/Lakes, Parks & Procedural 3D Urban Block Massing!
        var landAreas: [PrecomputedLandArea] = []
        var buildings3D: [Precomputed3DBuilding] = []
        var buildingCentroids: [OsmCoord] = []

        for area in areas {
            switch area.kind {
            case .water:
                let ribbonW = area.heightMeters < 0 ? abs(area.heightMeters) * 2.0 : 0.0
                landAreas.append(PrecomputedLandArea(id: area.id, coordinates: area.coordinates, isWater: true, ribbonWidthMeters: ribbonW, name: area.name))
            case .park:
                landAreas.append(PrecomputedLandArea(id: area.id, coordinates: area.coordinates, isWater: false, ribbonWidthMeters: 0, name: area.name))
            case .building:
                guard area.coordinates.count >= 4 else { continue }
                var sumLat = 0.0, sumLon = 0.0
                let nPts = max(1, area.coordinates.count - 1)
                for i in 0..<nPts {
                    sumLat += area.coordinates[i].latitude
                    sumLon += area.coordinates[i].longitude
                }
                let centroid = OsmCoord(latitude: sumLat / Double(nPts), longitude: sumLon / Double(nPts))
                buildingCentroids.append(centroid)
                buildings3D.append(Precomputed3DBuilding(
                    id: area.id,
                    footprint: area.coordinates,
                    heightMeters: max(6.5, min(465.0, area.heightMeters)),
                    name: area.name,
                    isSyntheticBlock: false
                ))
            }
        }

        // Synthesize realistic 3D urban block shophouses/buildings along city streets where OSM lacks building footprints
        let syntheticBlocks = synthesizeUrban3DBlocks(
            roads: roads,
            surfaces: roadSurfaces,
            existingCentroids: buildingCentroids,
            landAreas: landAreas
        )
        buildings3D.append(contentsOf: syntheticBlocks)

        // Filter out any roadside signpost whose pole accidentally landed inside an intersecting road's asphalt!
        let curbSafeSigns = mapSigns.filter { ms in
            let cosLat = max(0.2, cos(ms.coordinate.latitude * .pi / 180.0))
            for surf in roadSurfaces where surf.layer == ms.layer && !surf.isTunnel && surf.coordinates.count >= 2 {
                let clearHalf = surf.widthM * 0.5 + 0.35
                for i in 0..<(surf.coordinates.count - 1) {
                    let a = surf.coordinates[i], b = surf.coordinates[i + 1]
                    let ax = (a.longitude - ms.coordinate.longitude) * 111320.0 * cosLat
                    let ay = (a.latitude - ms.coordinate.latitude) * 111320.0
                    let bx = (b.longitude - ms.coordinate.longitude) * 111320.0 * cosLat
                    let by = (b.latitude - ms.coordinate.latitude) * 111320.0
                    let dx = bx - ax, dy = by - ay
                    let len2 = dx * dx + dy * dy
                    let t = len2 < 1e-4 ? 0.0 : max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                    if hypot(ax + t * dx, ay + t * dy) < clearHalf {
                        return false
                    }
                }
            }
            return true
        }

        // Deduplicate stopBars that sit right on top of a crosswalk (crosswalks already render a crisp stop bar)
        let cleanStopBars = stopBars.filter { sb in
            !crosswalks.contains { approxMeters(from: $0.coordinate, to: sb.startCoord) < 11.0 }
        }

        let filteredArrows = laneArrows.filter { arrow in
            !crosswalks.contains { approxMeters(from: $0.coordinate, to: arrow.coordinate) < 8.5 }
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
            stopBars: cleanStopBars,
            goreChevrons: goreChevrons,
            mapSigns: curbSafeSigns,
            roadLabels: roadLabels,
            mapGantries: mapGantries,
            buildings3D: buildings3D,
            landAreas: landAreas
        )
    }

    /// Generates clean, collision-verified 3D urban building footprints set back behind street sidewalks
    /// so the entire city map has rich 3D architectural massing without EVER touching a road or intersection!
    private func synthesizeUrban3DBlocks(
        roads: [OsmRoadGeometry],
        surfaces: [PrecomputedRoadSurface],
        existingCentroids: [OsmCoord],
        landAreas: [PrecomputedLandArea]
    ) -> [Precomputed3DBuilding] {
        guard let first = surfaces.first?.coordinates.first else { return [] }
        let cosLat = max(0.2, cos(first.latitude * .pi / 180.0))
        let baseLat = first.latitude
        let baseLon = first.longitude
        let cellM = 36.0

        struct BlockCell: Hashable { let cx: Int; let cy: Int }
        struct SegM { let ax: Double; let ay: Double; let bx: Double; let by: Double; let clearR: Double }

        var segGrid: [BlockCell: [SegM]] = [:]
        for surf in surfaces where !surf.isTunnel && surf.coordinates.count >= 2 {
            let clearR = surf.widthM * 0.5 + 2.6
            for i in 0..<(surf.coordinates.count - 1) {
                let a = surf.coordinates[i], b = surf.coordinates[i + 1]
                let ax = (a.longitude - baseLon) * 111320.0 * cosLat
                let ay = (a.latitude - baseLat) * 111320.0
                let bx = (b.longitude - baseLon) * 111320.0 * cosLat
                let by = (b.latitude - baseLat) * 111320.0
                let minX = Int(floor((min(ax, bx) - clearR) / cellM))
                let maxX = Int(floor((max(ax, bx) + clearR) / cellM))
                let minY = Int(floor((min(ay, by) - clearR) / cellM))
                let maxY = Int(floor((max(ay, by) + clearR) / cellM))
                guard (maxX - minX) <= 8 && (maxY - minY) <= 8 else { continue }
                let sm = SegM(ax: ax, ay: ay, bx: bx, by: by, clearR: clearR)
                for gx in minX...maxX {
                    for gy in minY...maxY {
                        segGrid[BlockCell(cx: gx, cy: gy), default: []].append(sm)
                    }
                }
            }
        }

        var occupiedGrid: [BlockCell: [(x: Double, y: Double, r: Double)]] = [:]
        func registerOccupied(x: Double, y: Double, r: Double) {
            let cell = BlockCell(cx: Int(floor(x / cellM)), cy: Int(floor(y / cellM)))
            occupiedGrid[cell, default: []].append((x, y, r))
        }
        for c in existingCentroids {
            registerOccupied(
                x: (c.longitude - baseLon) * 111320.0 * cosLat,
                y: (c.latitude - baseLat) * 111320.0,
                r: 17.0
            )
        }
        for la in landAreas {
            for c in la.coordinates {
                registerOccupied(
                    x: (c.longitude - baseLon) * 111320.0 * cosLat,
                    y: (c.latitude - baseLat) * 111320.0,
                    r: max(15.0, la.ribbonWidthMeters * 0.65)
                )
            }
        }

        func isBoxClear(cx: Double, cy: Double, radius: Double) -> Bool {
            let bc = BlockCell(cx: Int(floor(cx / cellM)), cy: Int(floor(cy / cellM)))
            for dx in -1...1 {
                for dy in -1...1 {
                    let nb = BlockCell(cx: bc.cx + dx, cy: bc.cy + dy)
                    if let occs = occupiedGrid[nb] {
                        for o in occs where hypot(cx - o.x, cy - o.y) < (radius + o.r) {
                            return false
                        }
                    }
                    if let segs = segGrid[nb] {
                        for s in segs {
                            let sdx = s.bx - s.ax, sdy = s.by - s.ay
                            let l2 = sdx * sdx + sdy * sdy
                            let t = l2 < 1e-4 ? 0.0 : max(0.0, min(1.0, ((cx - s.ax) * sdx + (cy - s.ay) * sdy) / l2))
                            let d = hypot((cx - s.ax) - t * sdx, (cy - s.ay) - t * sdy)
                            if d < s.clearR + radius * 0.82 {
                                return false
                            }
                        }
                    }
                }
            }
            return true
        }

        var result: [Precomputed3DBuilding] = []
        var nextSynId: Int64 = -10_000

        for road in roads where !road.isBridge && !road.isTunnel && road.layer == 0 && !road.isRoundabout {
            let hw = road.highwayType
            guard hw == "primary" || hw == "secondary" || hw == "tertiary" || hw == "residential" || hw == "unclassified" else { continue }
            let lenM = polylineLengthMeters(road.coordinates)
            guard lenM >= 36.0 else { continue }
            let lanes = max(1, road.lanes)
            let halfRoadW = (lanes == 1 ? Self.singleAlleyWidthM : Double(lanes) * Self.effectiveLaneWidth(for: road, totalLanes: lanes)) * 0.5

            var s = 16.0
            while s <= lenM - 16.0 && result.count < 420 {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: s) {
                    let hashSeed = abs(Int(road.id & 0xFFFF) &* 31 &+ Int(s * 10))
                    let lotW = (road.isMajor ? 14.0 : 10.5) + Double(hashSeed % 5) * 1.4
                    let lotD = (road.isMajor ? 13.0 : 10.0) + Double((hashSeed / 5) % 4) * 1.5
                    let bRadius = hypot(lotW * 0.5, lotD * 0.5)
                    let radFwd = sp.bearingDeg * .pi / 180.0
                    let fx = sin(radFwd), fy = cos(radFwd)
                    let rx = cos(radFwd), ry = -sin(radFwd)
                    let sx = (sp.coord.longitude - baseLon) * 111320.0 * cosLat
                    let sy = (sp.coord.latitude - baseLat) * 111320.0

                    for side in [-1.0, 1.0] {
                        let centerOff = halfRoadW + 3.4 + lotD * 0.5
                        let cx = sx + rx * (side * centerOff)
                        let cy = sy + ry * (side * centerOff)
                        if isBoxClear(cx: cx, cy: cy, radius: bRadius) {
                            registerOccupied(x: cx, y: cy, r: bRadius * 0.92)
                            let hw2 = lotW * 0.5, hd2 = lotD * 0.5
                            let localCorners: [(Double, Double)] = [
                                (-hw2, -hd2), (hw2, -hd2), (hw2, hd2), (-hw2, hd2), (-hw2, -hd2)
                            ]
                            let poly: [OsmCoord] = localCorners.map { (u, v) in
                                let wx = cx + fx * u + rx * v
                                let wy = cy + fy * u + ry * v
                                return OsmCoord(
                                    latitude: baseLat + wy / 111320.0,
                                    longitude: baseLon + wx / (111320.0 * cosLat)
                                )
                            }
                            let hM: Double = road.isMajor
                                ? (15.0 + Double((hashSeed + Int(side + 2)) % 6) * 3.8)
                                : (9.5 + Double((hashSeed + Int(side + 2)) % 4) * 3.0)
                            nextSynId -= 1
                            result.append(Precomputed3DBuilding(
                                id: nextSynId,
                                footprint: poly,
                                heightMeters: hM,
                                name: "",
                                isSyntheticBlock: true
                            ))
                        }
                    }
                }
                s += road.isMajor ? 22.0 : 20.0
            }
        }
        return result
    }

    private static func inferredVietnamSpeedKmh(for road: OsmRoadGeometry) -> Int {
        switch road.highwayType {
        case "motorway": return 100
        case "motorway_link", "trunk_link": return 60
        case "trunk": return (road.isOneWay || road.lanes >= 3) ? 80 : 60
        case "primary": return (road.isOneWay || road.lanes >= 3) ? 60 : 50
        case "secondary": return (road.isOneWay && road.lanes >= 3) ? 60 : 50
        default: return 50
        }
    }

    private func offsetSinglePointMeters(_ origin: OsmCoord, bearingDeg: Double, distM: Double) -> OsmCoord {
        let rad = bearingDeg * .pi / 180.0
        let cosLat = max(0.2, cos(origin.latitude * .pi / 180.0))
        let dLat = (cos(rad) * distM) / 111320.0
        let dLon = (sin(rad) * distM) / (111320.0 * cosLat)
        return OsmCoord(latitude: origin.latitude + dLat, longitude: origin.longitude + dLon)
    }

    private func buildHermiteArc(from pIn: OsmCoord, bearingInDeg: Double, to pOut: OsmCoord, bearingOutDeg: Double, steps: Int) -> [OsmCoord] {
        let cosLat = max(0.2, cos(((pIn.latitude + pOut.latitude) * 0.5) * .pi / 180.0))
        let mPerLon = 111320.0 * cosLat
        let mPerLat = 111320.0
        let dxM = (pOut.longitude - pIn.longitude) * mPerLon
        let dyM = (pOut.latitude - pIn.latitude) * mPerLat
        let chordM = hypot(dxM, dyM)
        guard chordM >= 2.0 else { return [pIn, pOut] }
        let tanScale = max(2.5, min(20.0, chordM * 0.52))
        let rIn = bearingInDeg * .pi / 180.0
        let rOut = bearingOutDeg * .pi / 180.0
        let tInX = sin(rIn) * tanScale, tInY = cos(rIn) * tanScale
        let tOutX = sin(rOut) * tanScale, tOutY = cos(rOut) * tanScale
        var pts: [OsmCoord] = [pIn]
        for s in 1..<steps {
            let t = Double(s) / Double(steps)
            let t2 = t * t, t3 = t2 * t
            let h10 = t3 - 2.0 * t2 + t
            let h01 = -2.0 * t3 + 3.0 * t2
            let h11 = t3 - t2
            let xM = h10 * tInX + h01 * dxM + h11 * tOutX
            let yM = h10 * tInY + h01 * dyM + h11 * tOutY
            pts.append(OsmCoord(latitude: pIn.latitude + yM / mPerLat, longitude: pIn.longitude + xM / mPerLon))
        }
        pts.append(pOut)
        return pts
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

    func applyBidirectionalTaperTransition(
        _ coords: [OsmCoord],
        startOffsetM: Double,
        midOffsetM: Double,
        endOffsetM: Double,
        taperLengthM: Double = 24.0,
        refLat: Double
    ) -> [OsmCoord] {
        guard coords.count >= 2 else { return coords }
        let hasStart = abs(startOffsetM - midOffsetM) >= 0.04
        let hasEnd = abs(endOffsetM - midOffsetM) >= 0.04
        if !hasStart && !hasEnd {
            return offsetPolylineMeters(coords, offsetM: midOffsetM, refLat: refLat)
        }

        let totalLenM = polylineLengthMeters(coords)
        let startZoneM = hasStart ? min(taperLengthM, totalLenM * (hasEnd ? 0.44 : 0.85)) : 0.0
        let endZoneM = hasEnd ? min(taperLengthM, totalLenM * (hasStart ? 0.44 : 0.85)) : 0.0
        let endStartDistM = max(startZoneM, totalLenM - endZoneM)

        var dense: [(coord: OsmCoord, distM: Double)] = []
        var walkedM = 0.0
        dense.append((coords[0], 0.0))
        for i in 0..<(coords.count - 1) {
            let a = coords[i]
            let b = coords[i + 1]
            let segLen = approxMeters(from: a, to: b)
            if segLen < 1e-4 { continue }
            let segEnd = walkedM + segLen
            let touchesTaper = (hasStart && walkedM < startZoneM) || (hasEnd && segEnd > endStartDistM)
            if touchesTaper {
                let subSteps = max(2, Int(ceil(segLen / 3.0)))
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
            if hasStart && startZoneM > 0.1 && item.distM < startZoneM {
                let u = max(0.0, min(1.0, item.distM / startZoneM))
                let ease = 0.5 - 0.5 * cos(.pi * u)
                return startOffsetM + (midOffsetM - startOffsetM) * ease
            } else if hasEnd && endZoneM > 0.1 && item.distM > endStartDistM {
                let u = max(0.0, min(1.0, (item.distM - endStartDistM) / endZoneM))
                let ease = 0.5 - 0.5 * cos(.pi * u)
                return midOffsetM + (endOffsetM - midOffsetM) * ease
            } else {
                return midOffsetM
            }
        }
        return offsetPolylineMetersVariable(denseCoords, offsetsM: offsetsM, refLat: refLat)
    }

    func applyTaperTransition(
        _ coords: [OsmCoord],
        startOffsetM: Double,
        endOffsetM: Double,
        taperLengthM: Double = 24.0,
        refLat: Double
    ) -> [OsmCoord] {
        applyBidirectionalTaperTransition(
            coords,
            startOffsetM: startOffsetM,
            midOffsetM: startOffsetM,
            endOffsetM: endOffsetM,
            taperLengthM: taperLengthM,
            refLat: refLat
        )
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
            var n1x = 0.0, n1y = 0.0, has1 = false
            var n2x = 0.0, n2y = 0.0, has2 = false
            if i > 0 {
                let dx = pts[i].x - pts[i - 1].x
                let dy = pts[i].y - pts[i - 1].y
                let l = hypot(dx, dy)
                if l > 0.05 {
                    n1x = dy / l
                    n1y = -dx / l
                    has1 = true
                }
            }
            if i < pts.count - 1 {
                let dx = pts[i + 1].x - pts[i].x
                let dy = pts[i + 1].y - pts[i].y
                let l = hypot(dx, dy)
                if l > 0.05 {
                    n2x = dy / l
                    n2y = -dx / l
                    has2 = true
                }
            }
            let nx: Double
            let ny: Double
            var miterScale = 1.0
            if has1 && has2 {
                let bx = n1x + n2x
                let by = n1y + n2y
                let bl = hypot(bx, by)
                if bl > 0.15 {
                    nx = bx / bl
                    ny = by / bl
                    let cosHalf = max(0.72, nx * n1x + ny * n1y)
                    miterScale = min(1.22, 1.0 / cosHalf)
                } else {
                    nx = n2x
                    ny = n2y
                }
            } else if has2 {
                nx = n2x; ny = n2y
            } else if has1 {
                nx = n1x; ny = n1y
            } else {
                nx = 0; ny = 0
            }
            let off = offsetsM[i] * miterScale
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

    // MARK: - Topology-Connected Viterbi HD Lane-Level Purple Route Engine (v3.7)
    private struct RoadWayLanes {
        let roadId: Int64
        let totalLanes: Int
        let lanes: [PrecomputedLaneCenterline]
        let startKey: NodeGridKey
        let endKey: NodeGridKey
        let nodeKeys: Set<NodeGridKey>
    }

    private struct SpatialCellKey: Hashable {
        let gx: Int
        let gy: Int
    }

    private struct IndexedRoadSegment {
        let roadId: Int64
        let a: OsmCoord
        let b: OsmCoord
        let bearingDeg: Double
    }

    private struct RouteSample {
        let coord: OsmCoord
        let sM: Double
        var bearingDeg: Double
    }

    private struct TurnAnchor {
        let sTurnM: Double
        /// -1 = left / U-turn, +1 = right turn / right slip-ramp
        let dir: Int
        /// Optional exact exit lane index on the upstream way (e.g. slip-ramp / fork exit lane)
        var exactUpstreamLane: Int? = nil
    }

    /// Snaps a navigation route polyline onto exact individual SuperMap HD lane centerlines using
    /// Topology-Connected Viterbi Map-Matching + Physical Lane-Continuity Alignment:
    /// - Never jumps laterally across dividers between parallel main & frontage carriageways
    /// - Smoothly glides via cubic S-curves into exact slip-ramp / fork / turn lanes (even gentle 15° exits!)
    /// - Aligns physical receiving lane position across way transitions so ZERO rectangular steps (`|_`) occur
    /// - Traces roundabouts & turns smoothly with displacement-clamped Gaussian curve polish!
    func buildLaneGuidedRouteCoordinates(
        rawPolyline: MKPolyline,
        steps: [NavRouteStep],
        mode: NavigationVehicleMode,
        activeTiles: [PrecomputedHdTile],
        preferredUserLaneIndex: Int? = nil,
        userCoordinate: CLLocationCoordinate2D? = nil
    ) -> [CLLocationCoordinate2D] {
        let count = rawPolyline.pointCount
        guard count >= 2 else { return [] }
        let mpPtr = rawPolyline.points()
        var rawCoords: [CLLocationCoordinate2D] = []
        rawCoords.reserveCapacity(count)
        for i in 0..<count {
            rawCoords.append(mpPtr[i].coordinate)
        }

        // 1. Gather all available Z15 HD tiles covering the route (active viewport tiles + memory/disk cached tiles)
        var tilesByKey: [String: PrecomputedHdTile] = [:]
        for t in activeTiles {
            tilesByKey[t.tileKey] = t
        }
        var lastCheckedCoord: CLLocationCoordinate2D? = nil
        for c in rawCoords {
            if let prev = lastCheckedCoord {
                let dApprox = hypot(c.latitude - prev.latitude, c.longitude - prev.longitude) * 111320.0
                if dApprox < 240.0 { continue }
            }
            lastCheckedCoord = c
            let k = SlippyTileKey.tileKey(for: c, zoom: 15)
            if tilesByKey[k.tileKey] == nil, let hit = cachedTile(for: k) {
                tilesByKey[k.tileKey] = hit
            }
            if tilesByKey.count >= 56 { break }
        }
        guard !tilesByKey.isEmpty else { return rawCoords }

        // 2. Group lane centerlines by directed `roadId` & index OSM node topology keys
        var groupedByRoad: [Int64: [Int: PrecomputedLaneCenterline]] = [:]
        var surfCoordsByRoad: [Int64: [OsmCoord]] = [:]
        for tile in tilesByKey.values {
            for surf in tile.roadSurfaces where surf.coordinates.count >= 2 {
                if surfCoordsByRoad[surf.roadId] == nil {
                    surfCoordsByRoad[surf.roadId] = surf.coordinates
                    surfCoordsByRoad[-surf.roadId] = Array(surf.coordinates.reversed())
                }
                if surf.isTunnel && groupedByRoad[surf.roadId] == nil {
                    let b = bearingDegrees(from: surf.coordinates[0], to: surf.coordinates[surf.coordinates.count - 1])
                    groupedByRoad[surf.roadId] = [0: PrecomputedLaneCenterline(
                        roadId: surf.roadId,
                        laneIndex: 0,
                        totalLanes: 1,
                        turnPermissions: ["through"],
                        coordinates: surf.coordinates,
                        bearingDeg: b,
                        layer: surf.layer,
                        isBridge: false,
                        isTunnel: true
                    )]
                }
            }
            for cl in tile.laneCenterlines where cl.coordinates.count >= 2 {
                if groupedByRoad[cl.roadId]?[cl.laneIndex] == nil {
                    groupedByRoad[cl.roadId, default: [:]][cl.laneIndex] = cl
                }
            }
        }
        guard !groupedByRoad.isEmpty else { return rawCoords }

        var roadWays: [Int64: RoadWayLanes] = [:]
        var spatialGrid: [SpatialCellKey: [IndexedRoadSegment]] = [:]
        let cellScale = 1800.0 // ~61m grid cells

        for (rId, laneDict) in groupedByRoad {
            let sortedLanes = laneDict.values.sorted { $0.laneIndex < $1.laneIndex }
            guard !sortedLanes.isEmpty else { continue }
            let refLane = sortedLanes[sortedLanes.count / 2]
            let topoCoords = surfCoordsByRoad[rId] ?? refLane.coordinates
            let sKey = gridKey(for: topoCoords[0])
            let eKey = gridKey(for: topoCoords[topoCoords.count - 1])
            var nSet = Set<NodeGridKey>()
            nSet.reserveCapacity(topoCoords.count)
            for c in topoCoords { nSet.insert(gridKey(for: c)) }

            roadWays[rId] = RoadWayLanes(
                roadId: rId,
                totalLanes: sortedLanes.count,
                lanes: sortedLanes,
                startKey: sKey,
                endKey: eKey,
                nodeKeys: nSet
            )

            for i in 0..<(refLane.coordinates.count - 1) {
                let a = refLane.coordinates[i]
                let b = refLane.coordinates[i + 1]
                let segB = bearingDegrees(from: a, to: b)
                let seg = IndexedRoadSegment(roadId: rId, a: a, b: b, bearingDeg: segB)
                let minGX = Int(floor(min(a.latitude, b.latitude) * cellScale))
                let maxGX = Int(floor(max(a.latitude, b.latitude) * cellScale))
                let minGY = Int(floor(min(a.longitude, b.longitude) * cellScale))
                let maxGY = Int(floor(max(a.longitude, b.longitude) * cellScale))
                if (maxGX - minGX) <= 4 && (maxGY - minGY) <= 4 {
                    for gx in minGX...maxGX {
                        for gy in minGY...maxGY {
                            spatialGrid[SpatialCellKey(gx: gx, gy: gy), default: []].append(seg)
                        }
                    }
                } else {
                    let midKey = SpatialCellKey(gx: Int(floor((a.latitude + b.latitude) * 0.5 * cellScale)), gy: Int(floor((a.longitude + b.longitude) * 0.5 * cellScale)))
                    spatialGrid[midKey, default: []].append(seg)
                }
            }
        }

        func waysAreConnected(_ fromId: Int64, _ toId: Int64) -> Bool {
            if fromId == toId { return true }
            if fromId == -toId { return false }
            guard let wA = roadWays[fromId], let wB = roadWays[toId] else { return false }
            if wA.endKey == wB.startKey { return true }
            if wB.nodeKeys.contains(wA.endKey) || wA.nodeKeys.contains(wB.startKey) { return true }
            // Also check ~4.5m proximity between wA's end and wB's start (in case of quantized cell boundary)
            if abs(wA.endKey.latQ - wB.startKey.latQ) <= 2 && abs(wA.endKey.lonQ - wB.startKey.lonQ) <= 2 {
                return true
            }
            return false
        }

        // 3. Resample route uniformly every 3.0m up to 18 km for tight roundabout & ramp precision
        let stepM = 3.0
        let maxSnapDistM = 18000.0
        var samples: [RouteSample] = []
        samples.reserveCapacity(min(6000, count * 8))
        var tailCoords: [CLLocationCoordinate2D] = []

        let firstOsm = OsmCoord(latitude: rawCoords[0].latitude, longitude: rawCoords[0].longitude)
        samples.append(RouteSample(coord: firstOsm, sM: 0.0, bearingDeg: 0.0))
        var cumDist = 0.0
        var nextTargetS = stepM

        for i in 0..<(rawCoords.count - 1) {
            let a = OsmCoord(latitude: rawCoords[i].latitude, longitude: rawCoords[i].longitude)
            let b = OsmCoord(latitude: rawCoords[i + 1].latitude, longitude: rawCoords[i + 1].longitude)
            let segLen = approxMeters(from: a, to: b)
            if segLen < 0.05 { continue }

            if cumDist >= maxSnapDistM {
                tailCoords.append(rawCoords[i + 1])
                cumDist += segLen
                continue
            }

            while nextTargetS <= cumDist + segLen && nextTargetS <= maxSnapDistM {
                let frac = (nextTargetS - cumDist) / segLen
                let c = OsmCoord(
                    latitude: a.latitude + frac * (b.latitude - a.latitude),
                    longitude: a.longitude + frac * (b.longitude - a.longitude)
                )
                samples.append(RouteSample(coord: c, sM: nextTargetS, bearingDeg: 0.0))
                nextTargetS += stepM
            }
            cumDist += segLen
            if cumDist > maxSnapDistM && tailCoords.isEmpty {
                tailCoords.append(rawCoords[i + 1])
            }
        }
        let lastRawOsm = OsmCoord(latitude: rawCoords[rawCoords.count - 1].latitude, longitude: rawCoords[rawCoords.count - 1].longitude)
        if tailCoords.isEmpty, let lastSample = samples.last, approxMeters(from: lastSample.coord, to: lastRawOsm) > 0.6 {
            samples.append(RouteSample(coord: lastRawOsm, sM: cumDist, bearingDeg: 0.0))
        }
        guard samples.count >= 4 else { return rawCoords }

        for i in 0..<samples.count {
            let i0 = max(0, i - 2)
            let i1 = min(samples.count - 1, i + 2)
            samples[i].bearingDeg = (i1 > i0) ? bearingDegrees(from: samples[i0].coord, to: samples[i1].coord) : 0.0
        }

        // 4. Detect sharp geometric turn apexes (>= 32°) & explicit NavRouteStep maneuvers
        var rawTurns: [(sM: Double, dir: Int, mag: Double)] = []
        if samples.count >= 10 {
            for i in 4..<(samples.count - 5) {
                let bIn = bearingDegrees(from: samples[max(0, i - 4)].coord, to: samples[i].coord)
                let bOut = bearingDegrees(from: samples[i].coord, to: samples[min(samples.count - 1, i + 4)].coord)
                let delta = signedAngleDelta(from: bIn, to: bOut)
                if abs(delta) >= 32.0 {
                    rawTurns.append((samples[i].sM, delta < 0 ? -1 : 1, abs(delta)))
                }
            }
        }
        var turnAnchors: [TurnAnchor] = []
        for rt in rawTurns {
            if let lastIdx = turnAnchors.indices.last, abs(rt.sM - turnAnchors[lastIdx].sTurnM) < 32.0 {
                let prevS = turnAnchors[lastIdx].sTurnM
                let prevMag = rawTurns.first(where: { abs($0.sM - prevS) < 0.1 })?.mag ?? 0
                if rt.mag > prevMag {
                    turnAnchors[lastIdx] = TurnAnchor(sTurnM: rt.sM, dir: rt.dir, exactUpstreamLane: nil)
                }
            } else {
                turnAnchors.append(TurnAnchor(sTurnM: rt.sM, dir: rt.dir, exactUpstreamLane: nil))
            }
        }

        for st in steps {
            let low = st.instructions.lowercased()
            let dir: Int
            if low.contains("trái") || low.contains("quay đầu") || low.contains("left") || low.contains("u-turn") {
                dir = -1
            } else if low.contains("phải") || low.contains("right") || low.contains("lối ra") || low.contains("nhập") {
                dir = 1
            } else {
                continue
            }
            let targetC = OsmCoord(latitude: st.maneuverCoordinate.latitude, longitude: st.maneuverCoordinate.longitude)
            var bestS: Double? = nil
            var bestD = 32.0
            for sp in samples {
                let d = approxMeters(from: sp.coord, to: targetC)
                if d < bestD {
                    bestD = d
                    bestS = sp.sM
                }
            }
            if let sHit = bestS, !turnAnchors.contains(where: { abs($0.sTurnM - sHit) < 34.0 }) {
                turnAnchors.append(TurnAnchor(sTurnM: sHit, dir: dir, exactUpstreamLane: nil))
            }
        }

        // 5. Viterbi Dynamic Programming Map-Matching over Connected OSM Carriageways
        // Collect top-K candidate ways per sample, then find the minimum-cost connected path!
        var sampleCandidates: [[(roadId: Int64, emitCost: Double)]] = Array(repeating: [], count: samples.count)
        let sharpTurnBoxHalfM = 7.0

        for i in 0..<samples.count {
            let sp = samples[i]
            let isSharp90Corner = rawTurns.contains { $0.mag >= 52.0 && abs(sp.sM - $0.sM) <= sharpTurnBoxHalfM }
            if isSharp90Corner { continue }

            let gx = Int(floor(sp.coord.latitude * cellScale))
            let gy = Int(floor(sp.coord.longitude * cellScale))
            let cosLat = max(0.2, cos(sp.coord.latitude * .pi / 180.0))

            var bestByRoad: [Int64: Double] = [:]
            for dx in -1...1 {
                for dy in -1...1 {
                    guard let segs = spatialGrid[SpatialCellKey(gx: gx + dx, gy: gy + dy)] else { continue }
                    for seg in segs {
                        let hDiff = smallestAngleDiff(sp.bearingDeg, seg.bearingDeg)
                        guard hDiff <= 54.0 else { continue }

                        let ax = (seg.a.longitude - sp.coord.longitude) * 111320.0 * cosLat
                        let ay = (seg.a.latitude - sp.coord.latitude) * 111320.0
                        let bx = (seg.b.longitude - sp.coord.longitude) * 111320.0 * cosLat
                        let by = (seg.b.latitude - sp.coord.latitude) * 111320.0
                        let sdx = bx - ax
                        let sdy = by - ay
                        let len2 = sdx * sdx + sdy * sdy
                        let t = len2 < 1e-4 ? 0.0 : max(0.0, min(1.0, (-ax * sdx - ay * sdy) / len2))
                        let distM = hypot(ax + t * sdx, ay + t * sdy)

                        let wayLanes = roadWays[seg.roadId]?.totalLanes ?? 1
                        let maxSnapRadius = 13.5 + Double(wayLanes) * 1.9
                        guard distM <= maxSnapRadius else { continue }

                        let emit = distM + hDiff * 0.13
                        if let prevBest = bestByRoad[seg.roadId] {
                            if emit < prevBest { bestByRoad[seg.roadId] = emit }
                        } else {
                            bestByRoad[seg.roadId] = emit
                        }
                    }
                }
            }
            if !bestByRoad.isEmpty {
                sampleCandidates[i] = bestByRoad
                    .sorted { $0.value < $1.value }
                    .prefix(5)
                    .map { ($0.key, $0.value) }
            }
        }

        // Run Viterbi forward pass & backtrack across contiguous non-empty candidate runs
        var matchedRoadIds = Array<Int64?>(repeating: nil, count: samples.count)
        var runStart = 0
        while runStart < samples.count {
            while runStart < samples.count && sampleCandidates[runStart].isEmpty {
                runStart += 1
            }
            guard runStart < samples.count else { break }
            var runEnd = runStart
            while runEnd < samples.count && !sampleCandidates[runEnd].isEmpty {
                runEnd += 1
            }
            let len = runEnd - runStart
            var dpCosts: [[Double]] = Array(repeating: [], count: len)
            var dpBack: [[Int]] = Array(repeating: [], count: len)
            dpCosts[0] = sampleCandidates[runStart].map { $0.emitCost }
            dpBack[0] = Array(repeating: -1, count: sampleCandidates[runStart].count)

            for stepIdx in 1..<len {
                let candsNow = sampleCandidates[runStart + stepIdx]
                let candsPrev = sampleCandidates[runStart + stepIdx - 1]
                var costsNow = Array(repeating: Double.greatestFiniteMagnitude, count: candsNow.count)
                var backNow = Array(repeating: 0, count: candsNow.count)

                for (j, nowItem) in candsNow.enumerated() {
                    var bestTotal = Double.greatestFiniteMagnitude
                    var bestPrev = 0
                    for (p, prevItem) in candsPrev.enumerated() {
                        let trans: Double
                        if prevItem.roadId == nowItem.roadId {
                            trans = 0.0
                        } else if waysAreConnected(prevItem.roadId, nowItem.roadId) {
                            trans = 1.4
                        } else {
                            // Heavy penalty prevents jumping sideways onto disconnected parallel frontage/main roads!
                            trans = 22.0
                        }
                        let total = dpCosts[stepIdx - 1][p] + trans + nowItem.emitCost
                        if total < bestTotal {
                            bestTotal = total
                            bestPrev = p
                        }
                    }
                    costsNow[j] = bestTotal
                    backNow[j] = bestPrev
                }
                dpCosts[stepIdx] = costsNow
                dpBack[stepIdx] = backNow
            }

            var bestFinalIdx = 0
            var bestFinalCost = Double.greatestFiniteMagnitude
            for (j, c) in dpCosts[len - 1].enumerated() where c < bestFinalCost {
                bestFinalCost = c
                bestFinalIdx = j
            }
            var curChoice = bestFinalIdx
            for stepIdx in stride(from: len - 1, through: 0, by: -1) {
                matchedRoadIds[runStart + stepIdx] = sampleCandidates[runStart + stepIdx][curChoice].roadId
                if stepIdx > 0 {
                    curChoice = dpBack[stepIdx][curChoice]
                }
            }
            runStart = runEnd
        }

        // Helper: project `pt` perpendicularly onto a specific `PrecomputedLaneCenterline`
        func projectOntoLane(_ pt: OsmCoord, lane: PrecomputedLaneCenterline, refBearing: Double) -> (coord: OsmCoord, bearingDeg: Double) {
            let cosLat = max(0.2, cos(pt.latitude * .pi / 180.0))
            var bestC = pt
            var bestB = lane.bearingDeg
            var bestScore = Double.greatestFiniteMagnitude
            let coords = lane.coordinates
            for i in 0..<(coords.count - 1) {
                let a = coords[i]
                let b = coords[i + 1]
                let ax = (a.longitude - pt.longitude) * 111320.0 * cosLat
                let ay = (a.latitude - pt.latitude) * 111320.0
                let bx = (b.longitude - pt.longitude) * 111320.0 * cosLat
                let by = (b.latitude - pt.latitude) * 111320.0
                let dx = bx - ax
                let dy = by - ay
                let len2 = dx * dx + dy * dy
                if len2 < 1e-5 { continue }
                let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                let d = hypot(ax + t * dx, ay + t * dy)
                let segB = bearingDegrees(from: a, to: b)
                let hDiff = smallestAngleDiff(refBearing, segB)
                let sc = d + hDiff * 0.08
                if sc < bestScore {
                    bestScore = sc
                    bestC = OsmCoord(
                        latitude: a.latitude + t * (b.latitude - a.latitude),
                        longitude: a.longitude + t * (b.longitude - a.longitude)
                    )
                    bestB = segB
                }
            }
            return (bestC, bestB)
        }

        func chooseStraightLane(for way: RoadWayLanes) -> Int {
            let L = way.lanes.count
            guard L > 1 else { return 0 }
            var straightIndices: [Int] = []
            for idx in 0..<L {
                let perms = way.lanes[idx].turnPermissions
                let allowsThrough = perms.isEmpty || perms.contains("through") || perms.contains("none")
                let isDedicatedTurnOnly = !allowsThrough && perms.contains { $0.contains("left") || $0.contains("right") || $0 == "reverse" }
                if !isDedicatedTurnOnly {
                    straightIndices.append(idx)
                }
            }
            let pool = straightIndices.isEmpty ? Array(0..<L) : straightIndices
            if mode == .motorbike {
                return pool.last ?? (L - 1)
            }
            return pool[pool.count / 2]
        }

        func chooseTurnLane(for way: RoadWayLanes, dir: Int) -> Int {
            let L = way.lanes.count
            guard L > 1 else { return 0 }
            if dir < 0 {
                for idx in 0..<L {
                    if way.lanes[idx].turnPermissions.contains(where: { $0.contains("left") || $0 == "reverse" }) {
                        return idx
                    }
                }
                return 0
            } else {
                for idx in stride(from: L - 1, through: 0, by: -1) {
                    if way.lanes[idx].turnPermissions.contains(where: { $0.contains("right") }) {
                        return idx
                    }
                }
                return L - 1
            }
        }

        // 5B. Topological Fork & Way-Transition Physical Lane Alignment!
        // Detects EVERY transition `way_A -> way_B` (including gentle 15° slip-ramp exits & lane-count changes!)
        // so `way_A` smoothly S-curves into the exact physical lane feeding `way_B`, and `way_B` starts at the exact matching lane!
        var entrySlotOverrideBySample: [Int: (entrySlot: Double, anchorS: Double)] = [:]
        for i in 1..<samples.count {
            guard let rPrev = matchedRoadIds[i - 1],
                  let rNext = matchedRoadIds[i],
                  rPrev != rNext,
                  let wayA = roadWays[rPrev],
                  let wayB = roadWays[rNext] else { continue }

            let transCoord = samples[i].coord
            let refB = samples[i].bearingDeg
            let nextTargetIdx = chooseStraightLane(for: wayB)
            let bEntryPt = projectOntoLane(transCoord, lane: wayB.lanes[min(nextTargetIdx, wayB.lanes.count - 1)], refBearing: refB).coord

            // Which lane of `wayA` physically lines up closest with `wayB` at the fork/transition node?
            var bestExitIdxA = chooseStraightLane(for: wayA)
            var bestExitDist = Double.greatestFiniteMagnitude
            for kA in 0..<wayA.lanes.count {
                let pA = projectOntoLane(transCoord, lane: wayA.lanes[kA], refBearing: refB).coord
                let d = approxMeters(from: pA, to: bEntryPt)
                if d < bestExitDist {
                    bestExitDist = d
                    bestExitIdxA = kA
                }
            }
            if bestExitIdxA != chooseStraightLane(for: wayA) && wayA.lanes.count >= 2 {
                let dir = (bestExitIdxA == 0) ? -1 : 1
                let sTrans = samples[i].sM
                if !turnAnchors.contains(where: { abs($0.sTurnM - sTrans) < 28.0 }) {
                    turnAnchors.append(TurnAnchor(sTurnM: sTrans, dir: dir, exactUpstreamLane: bestExitIdxA))
                }
            }

            // And which continuous lane slot on `wayB` physically matches `wayA`'s exit coordinate at `samples[i - 1]`?
            let aExitCoord = projectOntoLane(samples[i - 1].coord, lane: wayA.lanes[bestExitIdxA], refBearing: samples[i - 1].bearingDeg).coord
            var bestEntryIdxB = 0
            var bestEntryDist = Double.greatestFiniteMagnitude
            for kB in 0..<wayB.lanes.count {
                let pB = projectOntoLane(transCoord, lane: wayB.lanes[kB], refBearing: refB).coord
                let d = approxMeters(from: aExitCoord, to: pB)
                if d < bestEntryDist {
                    bestEntryDist = d
                    bestEntryIdxB = kB
                }
            }
            // Stamp all consecutive samples on `rNext` within 42m of the transition so `wayB` glides smoothly from `bestEntryIdxB`!
            var fIdx = i
            while fIdx < samples.count && matchedRoadIds[fIdx] == rNext && (samples[fIdx].sM - samples[i].sM) <= 42.0 {
                entrySlotOverrideBySample[fIdx] = (Double(bestEntryIdxB), samples[i].sM)
                fIdx += 1
            }
        }
        turnAnchors.sort { $0.sTurnM < $1.sTurnM }

        let userNearStart: Bool = {
            guard let uc = userCoordinate else { return false }
            let uOsm = OsmCoord(latitude: uc.latitude, longitude: uc.longitude)
            return approxMeters(from: samples[0].coord, to: uOsm) <= 36.0
        }()

        // 6. Compute exact lane-interpolated coordinates for every matched sample
        var snappedCoords = Array<OsmCoord?>(repeating: nil, count: samples.count)
        var snappedBearings = Array<Double>(repeating: 0.0, count: samples.count)

        for i in 0..<samples.count {
            guard let rId = matchedRoadIds[i], let way = roadWays[rId] else { continue }
            let L = way.lanes.count
            let sM = samples[i].sM

            let straightIdx = chooseStraightLane(for: way)
            let nextTurn = turnAnchors.first { $0.sTurnM > sM }
            let prevTurn = turnAnchors.last { $0.sTurnM < sM }

            var slot = Double(straightIdx)

            // Post-turn receiving lane -> smoothstep into straight cruising lane
            if let pt = prevTurn {
                let distAfter = sM - pt.sTurnM
                if distAfter <= 48.0 {
                    let recvIdx = (pt.dir < 0) ? 0 : (L - 1)
                    if distAfter <= 12.0 {
                        slot = Double(recvIdx)
                    } else {
                        let u = max(0.0, min(1.0, (distAfter - 12.0) / 36.0))
                        let sm = u * u * (3.0 - 2.0 * u)
                        slot = Double(recvIdx) + (Double(straightIdx) - Double(recvIdx)) * sm
                    }
                }
            }

            // Physical way-transition continuity blend (eliminates ALL rectangular notches across lane-count changes & merges!)
            if let entryInfo = entrySlotOverrideBySample[i] {
                let distFromEntry = max(0.0, sM - entryInfo.anchorS)
                let u = max(0.0, min(1.0, distFromEntry / 38.0))
                let sm = u * u * (3.0 - 2.0 * u)
                slot = entryInfo.entrySlot + (slot - entryInfo.entrySlot) * sm
            }

            // Live snapped user lane blend over first 44m
            if userNearStart, let pref = preferredUserLaneIndex, pref >= 0 && pref < L && sM <= 44.0 {
                let u = max(0.0, min(1.0, sM / 44.0))
                let sm = u * u * (3.0 - 2.0 * u)
                slot = Double(pref) + (slot - Double(pref)) * sm
            }

            // Pre-turn / Pre-ramp progressive S-curve lane change (`88m -> 22m` before intersection or slip-ramp!)
            if let nt = nextTurn {
                let distAhead = nt.sTurnM - sM
                if distAhead <= 88.0 {
                    let turnIdx: Int
                    if let exact = nt.exactUpstreamLane, exact >= 0 && exact < L {
                        turnIdx = exact
                    } else {
                        turnIdx = chooseTurnLane(for: way, dir: nt.dir)
                    }
                    if distAhead <= 22.0 {
                        slot = Double(turnIdx)
                    } else {
                        let u = max(0.0, min(1.0, (88.0 - distAhead) / 66.0))
                        let sm = u * u * (3.0 - 2.0 * u)
                        slot = slot + (Double(turnIdx) - slot) * sm
                    }
                }
            }

            let clampedSlot = max(0.0, min(Double(L - 1), slot))
            let k0 = Int(floor(clampedSlot))
            let k1 = min(L - 1, k0 + 1)
            let frac = clampedSlot - Double(k0)

            let p0 = projectOntoLane(samples[i].coord, lane: way.lanes[k0], refBearing: samples[i].bearingDeg)
            if k1 == k0 || frac < 0.001 {
                snappedCoords[i] = p0.coord
                snappedBearings[i] = p0.bearingDeg
            } else {
                let p1 = projectOntoLane(samples[i].coord, lane: way.lanes[k1], refBearing: samples[i].bearingDeg)
                snappedCoords[i] = OsmCoord(
                    latitude: p0.coord.latitude + (p1.coord.latitude - p0.coord.latitude) * frac,
                    longitude: p0.coord.longitude + (p1.coord.longitude - p0.coord.longitude) * frac
                )
                snappedBearings[i] = p0.bearingDeg
            }
        }

        // 7. Assemble seamless polyline, bridging open 90° intersection boxes with tangent Cubic Hermite arcs
        var assembled: [OsmCoord] = []
        assembled.reserveCapacity(samples.count + 40)

        var idx = 0
        while idx < samples.count {
            if let hit = snappedCoords[idx] {
                if let prev = assembled.last, approxMeters(from: prev, to: hit) < 0.35 {
                    idx += 1
                    continue
                }
                assembled.append(hit)
                idx += 1
            } else {
                let gapStart = idx
                while idx < samples.count && snappedCoords[idx] == nil {
                    idx += 1
                }
                let gapEnd = idx

                if gapStart > 0 && gapEnd < samples.count,
                   let pIn = snappedCoords[gapStart - 1],
                   let pOut = snappedCoords[gapEnd] {
                    let gapDistM = samples[gapEnd].sM - samples[gapStart - 1].sM
                    if gapDistM <= 56.0 {
                        let arcPts = buildHermiteArc(
                            from: pIn,
                            bearingInDeg: snappedBearings[gapStart - 1],
                            to: pOut,
                            bearingOutDeg: snappedBearings[gapEnd],
                            steps: max(6, min(14, Int((gapDistM / 2.2).rounded())))
                        )
                        for ap in arcPts.dropFirst().dropLast() {
                            assembled.append(ap)
                        }
                        continue
                    }
                }

                // Smooth lateral-offset blend into/out of un-tiled distant regions
                let startOffLat: Double
                let startOffLon: Double
                if gapStart > 0, let pIn = snappedCoords[gapStart - 1] {
                    startOffLat = pIn.latitude - samples[gapStart - 1].coord.latitude
                    startOffLon = pIn.longitude - samples[gapStart - 1].coord.longitude
                } else {
                    startOffLat = 0; startOffLon = 0
                }
                let endOffLat: Double
                let endOffLon: Double
                if gapEnd < samples.count, let pOut = snappedCoords[gapEnd] {
                    endOffLat = pOut.latitude - samples[gapEnd].coord.latitude
                    endOffLon = pOut.longitude - samples[gapEnd].coord.longitude
                } else {
                    endOffLat = 0; endOffLon = 0
                }

                let s0 = (gapStart > 0) ? samples[gapStart - 1].sM : samples[gapStart].sM
                let s1 = (gapEnd < samples.count) ? samples[gapEnd].sM : samples[samples.count - 1].sM
                for k in gapStart..<gapEnd {
                    let rawC = samples[k].coord
                    let dFromStart = samples[k].sM - s0
                    let dToEnd = s1 - samples[k].sM
                    let wStart = (gapStart > 0 && dFromStart < 32.0) ? (1.0 - (dFromStart / 32.0)) : 0.0
                    let wEnd = (gapEnd < samples.count && dToEnd < 32.0) ? (1.0 - (dToEnd / 32.0)) : 0.0
                    let sSmooth = wStart * wStart * (3.0 - 2.0 * wStart)
                    let eSmooth = wEnd * wEnd * (3.0 - 2.0 * wEnd)
                    let dLat = startOffLat * sSmooth + endOffLat * eSmooth
                    let dLon = startOffLon * sSmooth + endOffLon * eSmooth
                    assembled.append(OsmCoord(latitude: rawC.latitude + dLat, longitude: rawC.longitude + dLon))
                }
            }
        }

        // 8. Displacement-Clamped (`<= 0.45m`) 2-Pass Gaussian 5-Tap Curve Polish:
        // Eliminates ALL polygonal micro-elbows at vertex joins while staying strictly inside the 3.0m lane!
        if assembled.count >= 7 {
            let anchorCopy = assembled
            for _ in 0..<2 {
                var next = assembled
                for j in 2..<(assembled.count - 2) {
                    let smLat = assembled[j - 2].latitude * 0.10 + assembled[j - 1].latitude * 0.24 + assembled[j].latitude * 0.32 + assembled[j + 1].latitude * 0.24 + assembled[j + 2].latitude * 0.10
                    let smLon = assembled[j - 2].longitude * 0.10 + assembled[j - 1].longitude * 0.24 + assembled[j].longitude * 0.32 + assembled[j + 1].longitude * 0.24 + assembled[j + 2].longitude * 0.10
                    let cand = OsmCoord(latitude: smLat, longitude: smLon)
                    let driftM = approxMeters(from: anchorCopy[j], to: cand)
                    if driftM <= 0.46 {
                        next[j] = cand
                    } else if driftM > 1e-4 {
                        let scale = 0.46 / driftM
                        next[j] = OsmCoord(
                            latitude: anchorCopy[j].latitude + (cand.latitude - anchorCopy[j].latitude) * scale,
                            longitude: anchorCopy[j].longitude + (cand.longitude - anchorCopy[j].longitude) * scale
                        )
                    }
                }
                assembled = next
            }
        }

        var finalCoords = assembled.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        if !tailCoords.isEmpty {
            finalCoords.append(contentsOf: tailCoords)
        }
        return finalCoords.count >= 2 ? finalCoords : rawCoords
    }
}
