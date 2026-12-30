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

        // Centered up to 4x4 Z15 grid (~4.9km x 4.9km) sorted radially from viewport center outward
        let spanX = min(3, rawMaxX - rawMinX)
        let spanY = min(3, rawMaxY - rawMinY)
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
    /// Clockwise compass heading of approaching traffic in degrees (0 = North, 90 = East)
    let facingHeadingDeg: Double
    let layer: Int
    let isBridge: Bool

    init(
        id: String,
        coordinate: OsmCoord,
        kind: MapVnSignKind,
        priority: Int,
        facingHeadingDeg: Double = 0.0,
        layer: Int,
        isBridge: Bool
    ) {
        self.id = id
        self.coordinate = coordinate
        self.kind = kind
        self.priority = priority
        self.facingHeadingDeg = facingHeadingDeg
        self.layer = layer
        self.isBridge = isBridge
    }
}

struct PrecomputedMapGantry: Codable, Equatable {
    let id: String
    let centerCoord: OsmCoord
    let leftFootCoord: OsmCoord
    let rightFootCoord: OsmCoord
    /// Clockwise compass heading of approaching traffic in degrees (0 = North, 90 = East)
    let headingDeg: Double
    let spanMeters: Double
    let title: String
    let laneTokens: [String]
    let isExpressway: Bool
    let layer: Int
    let isBridge: Bool
}

struct Precomputed3DBuilding: Codable, Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let heightMeters: Double
    let isProcedural: Bool
}

struct PrecomputedLandArea: Codable, Equatable {
    let id: Int64
    let coordinates: [OsmCoord]
    let isWater: Bool
    let isRibbon: Bool
    let ribbonWidthM: Double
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
    let endDirCoord: OsmCoord?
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
    let stopBars: [PrecomputedStopBar]
    let goreChevrons: [PrecomputedGoreChevron]
    let mapSigns: [PrecomputedMapSign]
    let mapGantries: [PrecomputedMapGantry]
    let buildings3D: [Precomputed3DBuilding]
    let landAreas: [PrecomputedLandArea]
    let roadLabels: [PrecomputedRoadLabel]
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
    // Locked uniform 3.20m independent 3D map lane widths + 0.48m raised 3D sidewalk curb
    static let majorLaneWidthM: Double = 3.20
    static let standardLaneWidthM: Double = 3.20
    static let singleAlleyWidthM: Double = 3.80
    static let outerCurbMarginM: Double = 0.48
    static let taperLengthM: Double = 24.0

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
        memoryCache.countLimit = 96
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            // v6 directory stores full 3D urban blocks, overhead gantries, land areas & disjoint junction dividers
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
                let pad = 0.0010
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
                let subGantries = masterTile.mapGantries.filter { self.coordInside($0.centerCoord, s: s, w: w, n: n, e: e) }
                let subBuildings = masterTile.buildings3D.filter { self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e) }
                let subLand = masterTile.landAreas.filter { self.polylineIntersects($0.coordinates, s: s, w: w, n: n, e: e) }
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
                    stopBars: subStopBars,
                    goreChevrons: subGores,
                    mapSigns: subSigns,
                    mapGantries: subGantries,
                    buildings3D: subBuildings,
                    landAreas: subLand,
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

    // MARK: - Core OSM-to-HD-Lane Compiler (Smooth Curves, Disjoint Junctions, Dual-Side 3D Signs, Gantries & 3D Blocks)
    private func compileHdTile(
        tileKey: String,
        roads rawRoads: [OsmRoadGeometry],
        features: [OsmSuperMapFeature],
        areas: [OsmAreaPolygon] = [],
        isCompleteTile: Bool
    ) -> PrecomputedHdTile {
        // 0. Weld <= 4.2m dead-end micro-gaps, harmonize named corridor lane counts & smooth curves (Chaikin locked at junctions)
        let roads = weldAndSmoothRoadNetwork(rawRoads)

        // 1. Build quantized node adjacency graph (~2.2m grid) for bidirectional width matching, bridge ramps & ALL interior/endpoint cross-junctions!
        var nodeDegree: [NodeGridKey: Int] = [:]
        var nodeHasGroundRoad: Set<NodeGridKey> = []
        var nodeHasBridgeRoad: Set<NodeGridKey> = []
        var outgoingByNode: [NodeGridKey: [OutgoingEdge]] = [:]
        var incidentByNode: [NodeGridKey: [IncidentWayEnd]] = [:]
        var nodeCoordByKey: [NodeGridKey: OsmCoord] = [:]
        var nodeBearingsAndHalfW: [NodeGridKey: [(roadId: Int64, bearingDeg: Double, halfW: Double, layer: Int, isTunnel: Bool)]] = [:]

        for road in roads where road.coordinates.count >= 2 {
            let isGround = !road.isBridge && !road.isTunnel && road.layer == 0
            let isBridge = road.isBridge || road.layer > 0
            let totalLanes = max(1, road.lanes)
            let laneW = Self.effectiveLaneWidth(for: road, totalLanes: totalLanes)
            let nomW = (totalLanes == 1) ? max(Self.singleAlleyWidthM, laneW) : (Double(totalLanes) * laneW)

            var seenInWay = Set<NodeGridKey>()
            for idx in 0..<road.coordinates.count {
                let c = road.coordinates[idx]
                let nk = gridKey(for: c)
                if nodeCoordByKey[nk] == nil { nodeCoordByKey[nk] = c }
                if seenInWay.insert(nk).inserted {
                    nodeDegree[nk, default: 0] += 1
                    if isGround { nodeHasGroundRoad.insert(nk) }
                    if isBridge { nodeHasBridgeRoad.insert(nk) }
                }
                if idx > 0 {
                    let bIn = bearingDegrees(from: c, to: road.coordinates[idx - 1])
                    nodeBearingsAndHalfW[nk, default: []].append((road.id, bIn, nomW * 0.5, road.layer, road.isTunnel))
                }
                if idx < road.coordinates.count - 1 {
                    let bOut = bearingDegrees(from: c, to: road.coordinates[idx + 1])
                    nodeBearingsAndHalfW[nk, default: []].append((road.id, bOut, nomW * 0.5, road.layer, road.isTunnel))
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

        // Compute true physical cross-junction clearing radii `R_junc` across ALL vertices (including mid-way intersections!)
        // Straight 2-way continuations (~180° collinear) get 0.0m clearing so lane dividers flow uninterrupted;
        // real cross/T-junctions (>= 24° non-collinear arm from another way on same layer) clear `maxCrossHalfW + 2.4m` so lines NEVER overlap!
        var crossJunctionClearRadiusByNode: [NodeGridKey: Double] = [:]
        for (nk, arms) in nodeBearingsAndHalfW where (nodeDegree[nk] ?? 0) >= 2 {
            var hasTrueCrossArm = false
            var maxHalfW = 3.2
            for i in 0..<arms.count {
                if arms[i].halfW > maxHalfW { maxHalfW = arms[i].halfW }
                for j in (i + 1)..<arms.count where arms[i].roadId != arms[j].roadId && arms[i].layer == arms[j].layer && arms[i].isTunnel == arms[j].isTunnel {
                    let diff = smallestAngleDiff(arms[i].bearingDeg, arms[j].bearingDeg)
                    // Not same-arm (~0°) and not straight opposite continuation (~180°)
                    if diff >= 22.0 && diff <= 158.0 {
                        hasTrueCrossArm = true
                    }
                }
            }
            if hasTrueCrossArm {
                crossJunctionClearRadiusByNode[nk] = min(18.5, max(4.8, maxHalfW + 2.4))
            }
        }

        var roadSurfaces: [PrecomputedRoadSurface] = []
        var laneDividers: [PrecomputedLaneDivider] = []
        var laneArrows: [PrecomputedLaneArrow] = []
        var laneCenterlines: [PrecomputedLaneCenterline] = []
        var stopBars: [PrecomputedStopBar] = []
        var goreChevrons: [PrecomputedGoreChevron] = []
        var mapSigns: [PrecomputedMapSign] = []
        var mapGantries: [PrecomputedMapGantry] = []
        var roadLabels: [PrecomputedRoadLabel] = []

        var placedLabelCoords: [OsmCoord] = []
        var placedSignCoords: [OsmCoord] = []
        var placedGantryCoords: [OsmCoord] = []
        var placedGoreKeys = Set<String>()
        var placedRoundaboutSignKeys = Set<String>()

        func isOutsideAllCarriageways(_ candidate: OsmCoord, layer: Int) -> Bool {
            for r in roads where !r.isTunnel && r.layer == layer && r.coordinates.count >= 2 {
                let rLanes = max(1, r.lanes)
                let rHalfW = (rLanes == 1 ? Self.singleAlleyWidthM : Double(rLanes) * Self.effectiveLaneWidth(for: r, totalLanes: rLanes)) * 0.5
                let clearance = rHalfW + 0.55
                for si in 0..<(r.coordinates.count - 1) {
                    if pointToSegmentMeters(candidate, a: r.coordinates[si], b: r.coordinates[si + 1]) < clearance {
                        return false
                    }
                }
            }
            return true
        }

        func tryAddMapSign(
            id: String,
            at coord: OsmCoord,
            kind: MapVnSignKind,
            priority: Int,
            facingHeadingDeg: Double = 0.0,
            layer: Int,
            isBridge: Bool,
            minSpacingM: Double = 42.0,
            requireCurbClearance: Bool = true
        ) {
            if requireCurbClearance && !isBridge && !isOutsideAllCarriageways(coord, layer: layer) {
                return
            }
            let tooClose = placedSignCoords.contains { approxMeters(from: $0, to: coord) < minSpacingM }
            guard !tooClose else { return }
            placedSignCoords.append(coord)
            mapSigns.append(PrecomputedMapSign(
                id: id,
                coordinate: coord,
                kind: kind,
                priority: priority,
                facingHeadingDeg: facingHeadingDeg,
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

            // Smoothly taper wider carriageway down to narrower straight-continuation neighbor at BOTH start and end!
            let startRoadWidthM: Double
            let startTotalLanes: Int
            if let up = bestStartAligned, up.nominalWidthM < roadWidthM - 0.12, (startDegree <= 2 || startTouchesBridgeRamp), totalLenM >= 10.0 {
                startRoadWidthM = up.nominalWidthM
                startTotalLanes = up.nominalLanes
            } else {
                startRoadWidthM = roadWidthM
                startTotalLanes = totalLanes
            }

            let endRoadWidthM: Double
            let endTotalLanes: Int
            if let dn = bestEndAligned, dn.nominalWidthM < roadWidthM - 0.12, (endDegree <= 2 || endTouchesBridgeRamp), totalLenM >= 10.0 {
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
            let isMajorApproachJunction = (endDegree >= 3) && (outgoingAtEnd.count >= 2 || !road.turnLanes.isEmpty) && !road.isRoundabout

            // 3. Internal N - 1 Lane Dividers + QCVN 2.2 Solid White Pre-Intersection Channelization Lines!
            let trimStartM = (startDegree >= 3 && !hasStartTaper) ? 6.2 : (startIsIntersection ? 2.0 : 0.0)
            let trimEndM = (endDegree >= 3 && !hasEndTaper) ? 6.5 : (endIsIntersection ? 2.0 : 0.0)
            let dividerBaseCoords = trimPolylineMeters(road.coordinates, trimStartM: trimStartM, trimEndM: trimEndM)
            let divBaseLenM = polylineLengthMeters(dividerBaseCoords)

            let startLaneW = Self.effectiveLaneWidth(for: road, totalLanes: startTotalLanes)
            let endLaneW = Self.effectiveLaneWidth(for: road, totalLanes: endTotalLanes)

            if dividerBaseCoords.count >= 2 && totalLanes >= 2 {
                if road.isOneWay {
                    for k in 1..<totalLanes {
                        let r = Double(k) / Double(totalLanes)
                        let sOff = (-Double(startTotalLanes) * 0.5 + r * Double(startTotalLanes)) * startLaneW
                        let mOff = (-Double(totalLanes) * 0.5 + Double(k)) * laneW
                        let eOff = (-Double(endTotalLanes) * 0.5 + r * Double(endTotalLanes)) * endLaneW
                        let divCoords = applyBidirectionalTaperTransition(
                            dividerBaseCoords,
                            startOffsetM: sOff,
                            midOffsetM: mOff,
                            endOffsetM: eOff,
                            taperLengthM: Self.taperLengthM,
                            refLat: refLat
                        )
                        if isMajorApproachJunction && divBaseLenM >= 26.0 {
                            let solidSpanM = min(20.0, divBaseLenM * 0.42)
                            let dashedPart = trimPolylineMeters(divCoords, trimStartM: 0.0, trimEndM: solidSpanM)
                            let solidPart = trimPolylineMeters(divCoords, trimStartM: max(0.0, divBaseLenM - solidSpanM), trimEndM: 0.0)
                            if dashedPart.count >= 2 {
                                laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: dashedPart, kind: .dashedWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                            }
                            if solidPart.count >= 2 {
                                laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: solidPart, kind: .solidWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                            }
                        } else {
                            laneDividers.append(PrecomputedLaneDivider(
                                roadId: road.id,
                                coordinates: divCoords,
                                kind: .dashedWhite,
                                layer: road.layer,
                                isBridge: road.isBridge,
                                isTunnel: false
                            ))
                        }
                    }
                } else if totalLanes == 2 {
                    if isMajorApproachJunction && divBaseLenM >= 24.0 {
                        let solidSpanM = min(16.0, divBaseLenM * 0.38)
                        let dashedPart = trimPolylineMeters(dividerBaseCoords, trimStartM: 0.0, trimEndM: solidSpanM)
                        let solidPart = trimPolylineMeters(dividerBaseCoords, trimStartM: max(0.0, divBaseLenM - solidSpanM), trimEndM: 0.0)
                        if dashedPart.count >= 2 {
                            laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: dashedPart, kind: .dashedYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                        }
                        if solidPart.count >= 2 {
                            laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: solidPart, kind: .centerDoubleYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                        }
                    } else {
                        laneDividers.append(PrecomputedLaneDivider(
                            roadId: road.id,
                            coordinates: dividerBaseCoords,
                            kind: .dashedYellow,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            isTunnel: false
                        ))
                    }
                } else {
                    let sepM = 0.24
                    let yellowLeft = offsetPolylineMeters(dividerBaseCoords, offsetM: -sepM, refLat: refLat)
                    let yellowRight = offsetPolylineMeters(dividerBaseCoords, offsetM: sepM, refLat: refLat)
                    laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: yellowLeft, kind: .centerDoubleYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                    laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: yellowRight, kind: .centerDoubleYellow, layer: road.layer, isBridge: road.isBridge, isTunnel: false))

                    let halfLanes = max(1, totalLanes / 2)
                    let startHalfLanes = max(1, startTotalLanes / 2)
                    let endHalfLanes = max(1, endTotalLanes / 2)
                    if halfLanes >= 2 {
                        for k in 1..<halfLanes {
                            let sD = Double(k) * (Double(startHalfLanes) / Double(halfLanes)) * startLaneW
                            let mD = Double(k) * laneW
                            let eD = Double(k) * (Double(endHalfLanes) / Double(halfLanes)) * endLaneW
                            let rightDiv = applyBidirectionalTaperTransition(dividerBaseCoords, startOffsetM: sD, midOffsetM: mD, endOffsetM: eD, taperLengthM: Self.taperLengthM, refLat: refLat)
                            let leftDiv = applyBidirectionalTaperTransition(dividerBaseCoords, startOffsetM: -sD, midOffsetM: -mD, endOffsetM: -eD, taperLengthM: Self.taperLengthM, refLat: refLat)

                            if isMajorApproachJunction && divBaseLenM >= 26.0 {
                                let solidSpanM = min(18.0, divBaseLenM * 0.40)
                                let rDash = trimPolylineMeters(rightDiv, trimStartM: 0.0, trimEndM: solidSpanM)
                                let rSolid = trimPolylineMeters(rightDiv, trimStartM: max(0.0, divBaseLenM - solidSpanM), trimEndM: 0.0)
                                if rDash.count >= 2 { laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: rDash, kind: .dashedWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false)) }
                                if rSolid.count >= 2 { laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: rSolid, kind: .solidWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false)) }
                            } else {
                                laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: rightDiv, kind: .dashedWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                            }
                            laneDividers.append(PrecomputedLaneDivider(roadId: road.id, coordinates: leftDiv, kind: .dashedWhite, layer: road.layer, isBridge: road.isBridge, isTunnel: false))
                        }
                    }
                }
            }

            // 3B. QCVN 7.1 Pre-Intersection Solid White Stop Bar & QCVN 4.1 Y-Split Gore Chevrons + Intersection Guide Arcs
            if isMajorApproachJunction && totalLenM >= 20.0 && totalLanes >= 2 {
                let stopDistM = max(4.0, totalLenM - 6.4)
                if let stopSample = samplePolylineMeters(road.coordinates, atDistanceM: stopDistM) {
                    let perpRightB = (stopSample.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0)
                    let leftStopM = road.isOneWay ? (-midHalfW + 0.25) : 0.25
                    let rightStopM = midHalfW - 0.25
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

            // Detect Y-Bifurcation Gore Island (e.g. main highway/overpass vs frontage slip ramp diverging at 10°..42°)
            if road.isOneWay && outgoingAtEnd.count >= 2 {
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

            // Subtle Dashed Left-Turn Intersection Guide Arc inside major multi-lane intersections
            if isMajorApproachJunction && forwardLanes >= 2 && road.isMajor && totalLenM >= 25.0 {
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

            // 5. Place Painted Lane Direction Arrows (2 rows on long major approaches for unmistakable clarity!)
            let hasMultiBranchJunction = outgoingAtEnd.count >= 2 || !road.turnLanes.isEmpty
            let shouldPlaceArrows = hasMultiBranchJunction && (road.isMajor || totalLanes >= 2) && totalLenM >= 22.0
            if shouldPlaceArrows {
                let firstBackM = min(32.0, max(16.0, totalLenM * 0.30))
                var rowDistances = [max(7.0, totalLenM - firstBackM)]
                if road.isMajor && totalLenM >= 78.0 && forwardLanes >= 2 {
                    rowDistances.append(max(12.0, totalLenM - firstBackM - 28.0))
                }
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

            // 6. Synthesize Upright Dual-Side Vietnamese QCVN 41:2019 Roadside Traffic Signs & 3D Space-Truss Gantries!
            let sideSignOffsetM = midHalfW + Self.outerCurbMarginM + 0.85

            // 6A. R.303 Roundabout Sign (`Vòng xuyến`)
            if road.isRoundabout {
                let rKey = "\(startKey.latQ / 12)_\(startKey.lonQ / 12)"
                if placedRoundaboutSignKeys.insert(rKey).inserted,
                   let sp = samplePolylineMeters(road.coordinates, atDistanceM: min(8.0, totalLenM * 0.35)) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "r303_\(road.id)", at: signPt, kind: .roundabout, priority: 3, facingHeadingDeg: sp.bearingDeg, layer: road.layer, isBridge: road.isBridge, minSpacingM: 32.0)
                }
            }

            // 6B. P.127 Maximum Speed Limit Sign (`30..120` QCVN Red-Rimmed Speed Sign — planted on BOTH curbs on major roads!)
            let resolvedSpeed: Int? = road.maxspeedKmh ?? (road.isMajor ? Self.inferredVietnamSpeedKmh(for: road) : nil)
            if let spd = resolvedSpeed, totalLenM >= 46.0, !road.isRoundabout {
                let dSpd = min(22.0, totalLenM * 0.28)
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: dSpd) {
                    let rightPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(
                        id: "p127_r_\(road.id)",
                        at: rightPt,
                        kind: .speedLimit(spd),
                        priority: (road.maxspeedKmh != nil || spd >= 60) ? 3 : 2,
                        facingHeadingDeg: sp.bearingDeg,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: road.isMajor ? 85.0 : 125.0
                    )
                    if road.isMajor && totalLanes >= 2 {
                        let leftFacing = road.isOneWay ? sp.bearingDeg : (sp.bearingDeg + 180.0).truncatingRemainder(dividingBy: 360.0)
                        let leftPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(
                            id: "p127_l_\(road.id)",
                            at: leftPt,
                            kind: .speedLimit(spd),
                            priority: 2,
                            facingHeadingDeg: leftFacing,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            minSpacingM: 12.0
                        )
                    }
                }
            }

            // 6C. P.104 No Motorbikes (Expressways / Flyovers) or P.103a No Cars (Dual-Side at entrance!)
            if (road.noMotorbike || road.noCar) && totalLenM >= 28.0 {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: min(14.0, totalLenM * 0.25)) {
                    let rightPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(
                        id: "access_r_\(road.id)",
                        at: rightPt,
                        kind: road.noMotorbike ? .noMoto : .noCars,
                        priority: 3,
                        facingHeadingDeg: sp.bearingDeg,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: 65.0
                    )
                    if road.isOneWay {
                        let leftPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(
                            id: "access_l_\(road.id)",
                            at: leftPt,
                            kind: road.noMotorbike ? .noMoto : .noCars,
                            priority: 3,
                            facingHeadingDeg: sp.bearingDeg,
                            layer: road.layer,
                            isBridge: road.isBridge,
                            minSpacingM: 10.0
                        )
                    }
                }
            }

            // 6D. P.102 No Entry (`Cấm đi ngược chiều`) at 1-way exit mouths meeting multi-way junctions (Dual-Side facing opposing traffic!)
            if road.isOneWay && !road.isRoundabout && endDegree >= 3 && road.isMajor && totalLenM >= 36.0 {
                let hasOpposingOneWayBlocked = incidentsAtEnd.contains { !$0.way.isOneWay || $0.way.id != road.id }
                if hasOpposingOneWayBlocked, let sp = samplePolylineMeters(road.coordinates, atDistanceM: max(4.0, totalLenM - 8.5)) {
                    let oppHeading = (sp.bearingDeg + 180.0).truncatingRemainder(dividingBy: 360.0)
                    let leftSidePt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "p102_l_\(road.id)", at: leftSidePt, kind: .noEntry, priority: 2, facingHeadingDeg: oppHeading, layer: road.layer, isBridge: road.isBridge, minSpacingM: 75.0)
                }
            }

            // 6E. R.412 Lane Allocation (`Phân làn Ô tô / Xe máy`), P.130 No Stopping & 3D Overhead Space-Truss Gantry (`Giá Long Môn 3D`)!
            if forwardLanes >= 2 && road.isMajor && totalLenM >= 72.0 && !road.isRoundabout {
                let gantryDist = max(24.0, min(totalLenM - 24.0, totalLenM * 0.54))
                if (forwardLanes >= 3 || isMajorApproachJunction),
                   let gp = samplePolylineMeters(road.coordinates, atDistanceM: gantryDist),
                   !placedGantryCoords.contains(where: { approxMeters(from: $0, to: gp.coord) < 165.0 }) {
                    let footOff = midHalfW + Self.outerCurbMarginM + 0.55
                    let lFoot = offsetSinglePointMeters(gp.coord, bearingDeg: (gp.bearingDeg - 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0), distM: footOff)
                    let rFoot = offsetSinglePointMeters(gp.coord, bearingDeg: (gp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: footOff)
                    if road.isBridge || (isOutsideAllCarriageways(lFoot, layer: road.layer) && isOutsideAllCarriageways(rFoot, layer: road.layer)) {
                        placedGantryCoords.append(gp.coord)
                        let gTitle = road.name.isEmpty ? (road.noMotorbike ? "CAO TỐC / LỐI ĐI Ô TÔ" : "PHÂN LÀN PHƯƠNG TIỆN") : road.name
                        mapGantries.append(PrecomputedMapGantry(
                            id: "gantry_\(road.id)",
                            centerCoord: gp.coord,
                            leftFootCoord: lFoot,
                            rightFootCoord: rFoot,
                            headingDeg: gp.bearingDeg,
                            spanMeters: footOff * 2.0,
                            title: gTitle,
                            laneTokens: inferredTokens,
                            isExpressway: road.highwayType == "motorway" || road.highwayType == "trunk" || road.noMotorbike,
                            layer: road.layer,
                            isBridge: road.isBridge
                        ))
                    }
                }

                if forwardLanes >= 3 && !road.noMotorbike, let sp = samplePolylineMeters(road.coordinates, atDistanceM: totalLenM * 0.44) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "r412_\(road.id)", at: signPt, kind: .laneAllocation, priority: 2, facingHeadingDeg: sp.bearingDeg, layer: road.layer, isBridge: road.isBridge, minSpacingM: 110.0)
                }
            } else if (road.highwayType == "primary" || road.highwayType == "secondary") && totalLenM >= 110.0 {
                if let sp = samplePolylineMeters(road.coordinates, atDistanceM: totalLenM * 0.56) {
                    let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                    tryAddMapSign(id: "p130_\(road.id)", at: signPt, kind: .noStopping, priority: 1, facingHeadingDeg: sp.bearingDeg, layer: road.layer, isBridge: road.isBridge, minSpacingM: 130.0)
                }
            }

            // 6F. P.123a / P.123b / P.124a Turn Prohibition Signs before intersections with blocked 1-way cross arms
            if endDegree >= 3 && road.isMajor && totalLenM >= 40.0 && !road.isRoundabout {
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
                        facingHeadingDeg: sp.bearingDeg,
                        layer: road.layer,
                        isBridge: road.isBridge,
                        minSpacingM: 65.0
                    )
                } else if road.isOneWay && forwardLanes >= 2 && isMajorApproachJunction,
                          !inferredTokens[0].contains("reverse"),
                          let sp = samplePolylineMeters(road.coordinates, atDistanceM: max(6.0, totalLenM - 19.0)) {
                    if abs(road.id) % 3 == 0 {
                        let signPt = offsetSinglePointMeters(sp.coord, bearingDeg: (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0), distM: sideSignOffsetM)
                        tryAddMapSign(id: "p124_\(road.id)", at: signPt, kind: .noUTurn, priority: 1, facingHeadingDeg: sp.bearingDeg, layer: road.layer, isBridge: road.isBridge, minSpacingM: 115.0)
                    }
                }
            }

            // 6G. W.201 Sharp Curve Warning Triangle (`Chỗ ngoặt nguy hiểm`) before >= 44° bends
            if road.coordinates.count >= 4 && totalLenM >= 55.0 && !road.isRoundabout {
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
                            facingHeadingDeg: b1,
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

        // 8. Pre-snap Zebra Crosswalks, 3D Traffic Signals & Feature-Based Vietnamese Signs (Stop, GiveWay, Cameras, SpeedBumps)
        var crosswalks: [PrecomputedCrosswalk] = []
        var placedCrossingCoords: [OsmCoord] = []
        for f in features {
            let fCoord = OsmCoord(latitude: f.latitude, longitude: f.longitude)
            let snapRoadSign = snapSignToNearestCurb(fCoord, roads: roads)
            switch f.kind {
            case .speedCamera:
                tryAddMapSign(id: "cam_\(f.id)", at: snapRoadSign.coord, kind: .speedCamera(f.maxspeedKmh), priority: 3, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 35.0, requireCurbClearance: false)
                continue
            case .redLightCamera:
                tryAddMapSign(id: "rlcam_\(f.id)", at: snapRoadSign.coord, kind: .redLightCamera, priority: 3, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 35.0, requireCurbClearance: false)
                continue
            case .stopSign:
                tryAddMapSign(id: "stop_\(f.id)", at: snapRoadSign.coord, kind: .stop, priority: 2, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 36.0, requireCurbClearance: false)
                continue
            case .giveWay:
                tryAddMapSign(id: "gw_\(f.id)", at: snapRoadSign.coord, kind: .giveWay, priority: 2, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 38.0, requireCurbClearance: false)
                continue
            case .miniRoundabout:
                tryAddMapSign(id: "mr_\(f.id)", at: snapRoadSign.coord, kind: .roundabout, priority: 3, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 35.0, requireCurbClearance: false)
                continue
            case .speedBump:
                tryAddMapSign(id: "bump_\(f.id)", at: snapRoadSign.coord, kind: .speedBump, priority: 1, facingHeadingDeg: snapRoadSign.bearingDeg, layer: 0, isBridge: false, minSpacingM: 48.0, requireCurbClearance: false)
                continue
            case .crossing, .trafficSignal:
                break
            }

            let cosLat = max(0.2, cos(f.latitude * .pi / 180.0))
            var bestDistM = 11.0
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
                        // Set back crossings & traffic signals cleanly behind physical junction clearing radius `R_junc`!
                        let endJuncR = crossJunctionClearRadiusByNode[gridKey(for: b)] ?? 0.0
                        let startJuncR = crossJunctionClearRadiusByNode[gridKey(for: a)] ?? 0.0
                        if segLenM >= 14.0 {
                            if t > 0.72 {
                                let setbackM = min(segLenM * 0.38, max(7.2, max(endJuncR + 1.8, surf.widthM * 0.62)))
                                snapC = offsetSinglePointMeters(b, bearingDeg: (bear + 180.0).truncatingRemainder(dividingBy: 360.0), distM: setbackM)
                            } else if t < 0.28 {
                                let setbackM = min(segLenM * 0.38, max(7.2, max(startJuncR + 1.8, surf.widthM * 0.62)))
                                snapC = offsetSinglePointMeters(a, bearingDeg: bear, distM: setbackM)
                            }
                        }
                        let dirPt = offsetSinglePointMeters(snapC, bearingDeg: bear, distM: 2.0)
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

            if let hit = bestMatch {
                // Prevent cluttered duplicate zebra crosswalks: enforce clean 28m spacing!
                let minGapM = hit.isTrafficSignal ? 24.0 : 28.0
                let tooClose = placedCrossingCoords.contains { approxMeters(from: $0, to: hit.coordinate) < minGapM }
                if tooClose { continue }
                placedCrossingCoords.append(hit.coordinate)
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
                    let cc = OsmCoord(latitude: camNode.latitude, longitude: camNode.longitude)
                    let snapCam = snapSignToNearestCurb(cc, roads: roads)
                    let kind: MapVnSignKind = camNode.isRedLightCamera && !camNode.isSpeedCamera
                        ? .redLightCamera
                        : .speedCamera(camNode.maxspeed)
                    tryAddMapSign(id: "vnoffcam_\(camNode.id)", at: snapCam.coord, kind: kind, priority: 3, facingHeadingDeg: snapCam.bearingDeg, layer: 0, isBridge: false, minSpacingM: 32.0, requireCurbClearance: false)
                }
            }
        }

        // 8C. Subtract ALL cross-junction clear circles `R_junc` AND zebra crosswalk zones from every lane divider
        // so dashed & solid lane markings from turning/intersecting directions NEVER cross or overlap!
        var junctionClearCircles: [(center: OsmCoord, radiusM: Double)] = []
        junctionClearCircles.reserveCapacity(crossJunctionClearRadiusByNode.count + crosswalks.count)
        for (nk, radM) in crossJunctionClearRadiusByNode {
            if let jc = nodeCoordByKey[nk] {
                junctionClearCircles.append((jc, radM))
            }
        }
        for cw in crosswalks where !cw.isTrafficSignal {
            junctionClearCircles.append((cw.coordinate, 3.2))
        }

        var disjointDividers: [PrecomputedLaneDivider] = []
        disjointDividers.reserveCapacity(laneDividers.count)
        for div in laneDividers {
            if div.isBridge || div.isTunnel || div.kind == .intersectionGuideArc || div.kind == .edgeSolidWhite {
                disjointDividers.append(div)
                continue
            }
            let pieces = clipDividerOutsideCircles(div.coordinates, circles: junctionClearCircles)
            for piece in pieces where piece.count >= 2 {
                disjointDividers.append(PrecomputedLaneDivider(
                    roadId: div.roadId,
                    coordinates: piece,
                    kind: div.kind,
                    layer: div.layer,
                    isBridge: div.isBridge,
                    isTunnel: div.isTunnel
                ))
            }
        }

        // 8D. Compile 3D Land Areas (Water / Parks) & Extruded 3D Urban Buildings (Real OSM + Procedural Urban Blocks!)
        var landAreas: [PrecomputedLandArea] = []
        var buildings3D: [Precomputed3DBuilding] = []
        for area in areas {
            switch area.kind {
            case .water:
                landAreas.append(PrecomputedLandArea(
                    id: area.id,
                    coordinates: area.coordinates,
                    isWater: true,
                    isRibbon: area.isRibbon,
                    ribbonWidthM: area.ribbonWidthM
                ))
            case .park:
                landAreas.append(PrecomputedLandArea(
                    id: area.id,
                    coordinates: area.coordinates,
                    isWater: false,
                    isRibbon: false,
                    ribbonWidthM: 0
                ))
            case .building:
                buildings3D.append(Precomputed3DBuilding(
                    id: area.id,
                    coordinates: area.coordinates,
                    heightMeters: area.heightMeters,
                    isProcedural: false
                ))
            }
        }
        if buildings3D.count < 160 {
            let synthBlocks = synthesizeUrban3DBlocks(roads: roads, existingBuildings: buildings3D, maxCount: 160 - buildings3D.count)
            buildings3D.append(contentsOf: synthBlocks)
        }

        // Deduplicate stopBars that sit right on top of a crosswalk (crosswalks already render a crisp stop bar)
        let cleanStopBars = stopBars.filter { sb in
            !crosswalks.contains { !$0.isTrafficSignal && approxMeters(from: $0.coordinate, to: sb.startCoord) < 10.0 }
        }

        let filteredArrows = laneArrows.filter { arrow in
            !crosswalks.contains { !$0.isTrafficSignal && approxMeters(from: $0.coordinate, to: arrow.coordinate) < 8.0 }
                && !junctionClearCircles.contains { approxMeters(from: $0.center, to: arrow.coordinate) < ($0.radiusM + 1.2) }
        }

        return PrecomputedHdTile(
            tileKey: tileKey,
            updatedAt: Date(),
            isCompleteTile: isCompleteTile,
            roadSurfaces: roadSurfaces,
            laneDividers: disjointDividers,
            laneArrows: filteredArrows,
            laneCenterlines: laneCenterlines,
            crosswalks: crosswalks,
            stopBars: cleanStopBars,
            goreChevrons: goreChevrons,
            mapSigns: mapSigns,
            mapGantries: mapGantries,
            buildings3D: buildings3D,
            landAreas: landAreas,
            roadLabels: roadLabels
        )
    }

    // MARK: - Smooth Road Network Welder, Disjoint Divider Clipper & 3D Urban Block Synthesizer
    private func pointToSegmentMeters(_ p: OsmCoord, a: OsmCoord, b: OsmCoord) -> Double {
        let cosLat = max(0.2, cos(p.latitude * .pi / 180.0))
        let ax = (a.longitude - p.longitude) * 111320.0 * cosLat
        let ay = (a.latitude - p.latitude) * 111320.0
        let bx = (b.longitude - p.longitude) * 111320.0 * cosLat
        let by = (b.latitude - p.latitude) * 111320.0
        let dx = bx - ax
        let dy = by - ay
        let len2 = dx * dx + dy * dy
        let t = len2 < 1e-6 ? 0.0 : max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
        return hypot(ax + t * dx, ay + t * dy)
    }

    private func snapSignToNearestCurb(_ pt: OsmCoord, roads: [OsmRoadGeometry]) -> (coord: OsmCoord, bearingDeg: Double) {
        let cosLat = max(0.2, cos(pt.latitude * .pi / 180.0))
        var bestD = 18.0
        var bestOut = (coord: pt, bearingDeg: 0.0)
        for r in roads where !r.isTunnel && r.coordinates.count >= 2 {
            let lanes = max(1, r.lanes)
            let halfW = (lanes == 1 ? Self.singleAlleyWidthM : Double(lanes) * Self.effectiveLaneWidth(for: r, totalLanes: lanes)) * 0.5
            let curbDist = halfW + Self.outerCurbMarginM + 0.85
            for i in 0..<(r.coordinates.count - 1) {
                let a = r.coordinates[i], b = r.coordinates[i + 1]
                let ax = (a.longitude - pt.longitude) * 111320.0 * cosLat
                let ay = (a.latitude - pt.latitude) * 111320.0
                let bx = (b.longitude - pt.longitude) * 111320.0 * cosLat
                let by = (b.latitude - pt.latitude) * 111320.0
                let dx = bx - ax, dy = by - ay
                let len2 = dx * dx + dy * dy
                if len2 < 1e-5 { continue }
                let t = max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
                let d = hypot(ax + t * dx, ay + t * dy)
                if d < bestD {
                    bestD = d
                    let mid = OsmCoord(latitude: a.latitude + t * (b.latitude - a.latitude), longitude: a.longitude + t * (b.longitude - a.longitude))
                    let bear = bearingDegrees(from: a, to: b)
                    let curb = offsetSinglePointMeters(mid, bearingDeg: (bear + 90.0).truncatingRemainder(dividingBy: 360.0), distM: curbDist)
                    bestOut = (curb, bear)
                }
            }
        }
        return bestOut
    }

    private func weldAndSmoothRoadNetwork(_ input: [OsmRoadGeometry]) -> [OsmRoadGeometry] {
        guard !input.isEmpty else { return input }

        // 1. Harmonize lane count across consecutive named segments of same directionality so road widths stay uniform!
        var laneVoteByName: [String: [Int: Int]] = [:]
        for r in input where !r.name.isEmpty && !r.isRoundabout && !r.highwayType.hasSuffix("_link") {
            let key = "\(r.name.lowercased())_\(r.isOneWay ? 1 : 0)_\(r.isBridge ? 1 : 0)"
            laneVoteByName[key, default: [:]][r.lanes, default: 0] += max(1, r.coordinates.count)
        }
        var dominantLanesByName: [String: Int] = [:]
        for (k, counts) in laneVoteByName {
            if let best = counts.max(by: { $0.value < $1.value })?.key {
                dominantLanesByName[k] = best
            }
        }

        // 2. Collect all vertices so <= 4.0m dead-end micro-gaps snap seamlessly onto adjacent ways
        var vertexCounts: [NodeGridKey: Int] = [:]
        var canonicalVertex: [NodeGridKey: OsmCoord] = [:]
        for r in input {
            for c in r.coordinates {
                let gk = gridKey(for: c)
                vertexCounts[gk, default: 0] += 1
                if canonicalVertex[gk] == nil { canonicalVertex[gk] = c }
            }
        }

        var output: [OsmRoadGeometry] = []
        output.reserveCapacity(input.count)

        for r in input where r.coordinates.count >= 2 {
            var coords = r.coordinates

            // Weld start/end micro-gaps <= 4.0m
            for endIdx in [0, coords.count - 1] {
                let c = coords[endIdx]
                let gk = gridKey(for: c)
                if (vertexCounts[gk] ?? 0) <= 1 {
                    var bestSnap: OsmCoord? = nil
                    var bestD = 4.0
                    for dLat in -2...2 {
                        for dLon in -2...2 {
                            let nk = NodeGridKey(latQ: gk.latQ + dLat, lonQ: gk.lonQ + dLon)
                            if nk != gk, let cand = canonicalVertex[nk] {
                                let d = approxMeters(from: c, to: cand)
                                if d > 0.02 && d < bestD {
                                    bestD = d
                                    bestSnap = cand
                                }
                            }
                        }
                    }
                    if let snap = bestSnap {
                        coords[endIdx] = snap
                    }
                }
            }

            // Junction-locked Chaikin curve smoothing (eliminates jagged angular bends while locking every shared intersection vertex!)
            if coords.count >= 3 && coords.count <= 90 {
                var smoothed: [OsmCoord] = [coords[0]]
                smoothed.reserveCapacity(coords.count * 2)
                for i in 1..<(coords.count - 1) {
                    let prev = coords[i - 1]
                    let curr = coords[i]
                    let next = coords[i + 1]
                    let isSharedJunction = (vertexCounts[gridKey(for: curr)] ?? 0) >= 2
                    let d1 = approxMeters(from: prev, to: curr)
                    let d2 = approxMeters(from: curr, to: next)
                    let bend = smallestAngleDiff(bearingDegrees(from: prev, to: curr), bearingDegrees(from: curr, to: next))
                    if isSharedJunction || bend < 6.0 || d1 < 3.5 || d2 < 3.5 {
                        smoothed.append(curr)
                    } else {
                        let cut1 = min(0.26, 4.5 / d1)
                        let cut2 = min(0.26, 4.5 / d2)
                        let q = OsmCoord(
                            latitude: curr.latitude + (prev.latitude - curr.latitude) * cut1,
                            longitude: curr.longitude + (prev.longitude - curr.longitude) * cut1
                        )
                        let s = OsmCoord(
                            latitude: curr.latitude + (next.latitude - curr.latitude) * cut2,
                            longitude: curr.longitude + (next.longitude - curr.longitude) * cut2
                        )
                        smoothed.append(q)
                        smoothed.append(s)
                    }
                }
                smoothed.append(coords[coords.count - 1])
                coords = smoothed
            }

            var harmonizedLanes = r.lanes
            if !r.name.isEmpty && !r.isRoundabout && !r.highwayType.hasSuffix("_link") {
                let key = "\(r.name.lowercased())_\(r.isOneWay ? 1 : 0)_\(r.isBridge ? 1 : 0)"
                if let dom = dominantLanesByName[key], abs(dom - r.lanes) <= 1 {
                    harmonizedLanes = dom
                }
            }

            output.append(OsmRoadGeometry(
                id: r.id,
                coordinates: coords,
                lanes: harmonizedLanes,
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
            ))
        }
        return output
    }

    private func clipDividerOutsideCircles(
        _ coords: [OsmCoord],
        circles: [(center: OsmCoord, radiusM: Double)]
    ) -> [[OsmCoord]] {
        guard coords.count >= 2, !circles.isEmpty else { return [coords] }

        // Fast bbox reject so distant circles cost zero math
        var minLat = coords[0].latitude, maxLat = coords[0].latitude
        var minLon = coords[0].longitude, maxLon = coords[0].longitude
        for c in coords {
            if c.latitude < minLat { minLat = c.latitude }
            if c.latitude > maxLat { maxLat = c.latitude }
            if c.longitude < minLon { minLon = c.longitude }
            if c.longitude > maxLon { maxLon = c.longitude }
        }
        let padDeg = 0.00025
        let nearby = circles.filter {
            $0.center.latitude >= minLat - padDeg && $0.center.latitude <= maxLat + padDeg &&
            $0.center.longitude >= minLon - padDeg && $0.center.longitude <= maxLon + padDeg
        }
        if nearby.isEmpty { return [coords] }

        // Subdivide segments longer than 2.4m near intersections and split into clean outside runs
        var runs: [[OsmCoord]] = []
        var currentRun: [OsmCoord] = []

        func isInsideAny(_ p: OsmCoord) -> Bool {
            for c in nearby {
                if approxMeters(from: p, to: c.center) < c.radiusM { return true }
            }
            return false
        }

        for i in 0..<(coords.count - 1) {
            let a = coords[i], b = coords[i + 1]
            let segLen = approxMeters(from: a, to: b)
            let steps = max(1, Int(ceil(segLen / 2.2)))
            for s in 0..<steps {
                if i > 0 && s == 0 { continue }
                let f = Double(s) / Double(steps)
                let pt = (s == 0) ? a : OsmCoord(
                    latitude: a.latitude + (b.latitude - a.latitude) * f,
                    longitude: a.longitude + (b.longitude - a.longitude) * f
                )
                if isInsideAny(pt) {
                    if currentRun.count >= 2 && polylineLengthMeters(currentRun) >= 2.2 {
                        runs.append(currentRun)
                    }
                    currentRun.removeAll(keepingCapacity: true)
                } else {
                    currentRun.append(pt)
                }
            }
            if i == coords.count - 2 {
                if isInsideAny(b) {
                    if currentRun.count >= 2 && polylineLengthMeters(currentRun) >= 2.2 {
                        runs.append(currentRun)
                    }
                    currentRun.removeAll(keepingCapacity: true)
                } else {
                    currentRun.append(b)
                }
            }
        }
        if currentRun.count >= 2 && polylineLengthMeters(currentRun) >= 2.2 {
            runs.append(currentRun)
        }
        return runs
    }

    private func synthesizeUrban3DBlocks(
        roads: [OsmRoadGeometry],
        existingBuildings: [Precomputed3DBuilding],
        maxCount: Int
    ) -> [Precomputed3DBuilding] {
        guard maxCount > 0 else { return [] }
        var synth: [Precomputed3DBuilding] = []
        var occupiedCenters: [OsmCoord] = existingBuildings.compactMap { $0.coordinates.first }
        var nextId: Int64 = 900_000_000

        for road in roads where !road.isBridge && !road.isTunnel && road.layer == 0 && !road.isRoundabout && road.coordinates.count >= 2 {
            if synth.count >= maxCount { break }
            let totalLen = polylineLengthMeters(road.coordinates)
            guard totalLen >= 42.0 else { continue }
            let lanes = max(1, road.lanes)
            let halfW = (lanes == 1 ? Self.singleAlleyWidthM : Double(lanes) * Self.effectiveLaneWidth(for: road, totalLanes: lanes)) * 0.5

            var d = 22.0
            while d <= totalLen - 20.0 && synth.count < maxCount {
                defer { d += 34.0 }
                guard let sp = samplePolylineMeters(road.coordinates, atDistanceM: d) else { continue }
                let bW = road.isMajor ? 16.0 : 12.5
                let bD = road.isMajor ? 14.0 : 11.0
                let setback = halfW + Self.outerCurbMarginM + 3.2 + bD * 0.5

                for side in [-1.0, 1.0] {
                    if synth.count >= maxCount { break }
                    let perpB = (sp.bearingDeg + side * 90.0 + 360.0).truncatingRemainder(dividingBy: 360.0)
                    let center = offsetSinglePointMeters(sp.coord, bearingDeg: perpB, distM: setback)

                    if occupiedCenters.contains(where: { approxMeters(from: $0, to: center) < 20.0 }) {
                        continue
                    }

                    // Ensure building corners never intrude onto any nearby street or intersection
                    let diagClearance = hypot(bW * 0.5, bD * 0.5) + 1.8
                    var clear = true
                    for other in roads where !other.isTunnel && other.coordinates.count >= 2 {
                        let oLanes = max(1, other.lanes)
                        let oHalfW = (oLanes == 1 ? Self.singleAlleyWidthM : Double(oLanes) * Self.effectiveLaneWidth(for: other, totalLanes: oLanes)) * 0.5
                        for si in 0..<(other.coordinates.count - 1) {
                            if pointToSegmentMeters(center, a: other.coordinates[si], b: other.coordinates[si + 1]) < (oHalfW + diagClearance) {
                                clear = false
                                break
                            }
                        }
                        if !clear { break }
                    }
                    guard clear else { continue }

                    occupiedCenters.append(center)
                    let fwd = sp.bearingDeg
                    let rgt = (sp.bearingDeg + 90.0).truncatingRemainder(dividingBy: 360.0)
                    let f1 = offsetSinglePointMeters(center, bearingDeg: fwd, distM: bW * 0.5)
                    let b1 = offsetSinglePointMeters(center, bearingDeg: (fwd + 180.0).truncatingRemainder(dividingBy: 360.0), distM: bW * 0.5)
                    let c0 = offsetSinglePointMeters(b1, bearingDeg: (rgt + 180.0).truncatingRemainder(dividingBy: 360.0), distM: bD * 0.5)
                    let c1 = offsetSinglePointMeters(f1, bearingDeg: (rgt + 180.0).truncatingRemainder(dividingBy: 360.0), distM: bD * 0.5)
                    let c2 = offsetSinglePointMeters(f1, bearingDeg: rgt, distM: bD * 0.5)
                    let c3 = offsetSinglePointMeters(b1, bearingDeg: rgt, distM: bD * 0.5)

                    let hBucket = Int(abs(road.id &+ nextId) % 5)
                    let baseH = road.isMajor ? [12.5, 16.5, 22.0, 28.0, 34.0][hBucket] : [8.5, 11.0, 13.5, 16.0, 18.5][hBucket]
                    synth.append(Precomputed3DBuilding(
                        id: nextId,
                        coordinates: [c0, c1, c2, c3],
                        heightMeters: baseH,
                        isProcedural: true
                    ))
                    nextId += 1
                }
            }
        }
        return synth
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
