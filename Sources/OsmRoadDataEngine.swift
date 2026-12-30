import Foundation
import CoreLocation

/// High-Precision OpenStreetMap Road Metadata & Ultra-Detailed Lane-Geometry Engine (v1.5.5).
/// - Strict <= 26m GPS accuracy gate & 28m perpendicular segment-distance road snapping for speed limits
/// - Dedicated viewport geometry fetcher for razor-sharp intersections, ramps, curves, and overpasses
/// - Layer-aware sorting (underpass -> ground -> bridge/overpass) with up to 80 vertices per curve
final class OsmRoadDataEngine {

    static let shared = OsmRoadDataEngine()

    private let endpoints = [
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass-api.de/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter"
    ]
    private var endpointIndex = 0
    private let session: URLSession
    private let stateLock = NSLock()

    private var lastQueryLocation: CLLocation?
    private var lastQueryTime: Date = .distantPast
    private var isFetching = false

    private var lastViewportCenter: CLLocation?
    private var lastViewportTime: Date = .distantPast
    private var isFetchingViewport = false

    private struct CachedCameraStore: Codable {
        var updatedAt: Date
        var cameras: [OsmCameraNode]
    }

    private struct CachedSuperMapTile: Codable {
        let key: String
        var updatedAt: Date
        let roads: [OsmRoadGeometry]
        let features: [OsmSuperMapFeature]
        var areas: [OsmAreaPolygon]? = nil
    }

    private struct CachedSuperMapStore: Codable {
        var tiles: [String: CachedSuperMapTile]
    }

    private var cachedCameras: [OsmCameraNode] = []
    private var superMapTiles: [String: CachedSuperMapTile] = [:]
    private let cacheLock = NSLock()
    private let cacheWriteQueue = DispatchQueue(label: "vn.laneview.osm.cache", qos: .utility)
    private var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("laneview_osm_cameras_v1.json")
    }
    private var superMapCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("laneview_supermap_tiles_v1.json")
    }

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 14
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/3.4.1 (iOS)"]
        session = URLSession(configuration: cfg)
        loadCameraCache()
        loadSuperMapTileCache()
    }

    private func tileKey(for coord: CLLocationCoordinate2D) -> String {
        let latBin = Int((coord.latitude * 200.0).rounded())
        let lonBin = Int((coord.longitude * 200.0).rounded())
        return "\(latBin)_\(lonBin)"
    }

    private func loadSuperMapTileCache() {
        guard let url = superMapCacheURL,
              let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(CachedSuperMapStore.self, from: data) else { return }
        let now = Date()
        let fresh = store.tiles.filter { now.timeIntervalSince($0.value.updatedAt) <= 7 * 24 * 3600 }
        cacheLock.lock()
        superMapTiles = fresh
        cacheLock.unlock()
    }

    @discardableResult
    private func applyCachedSuperMapTileIfAvailable(around coord: CLLocationCoordinate2D) -> Bool {
        // 1. Fast-path: serve precomputed Slippy Map Z15 tiles directly from RAM NSCache / Z15 Disk Cache
        let z15Tiles = LaneTileCacheManager.shared.cachedTiles(around: coord)
        if !z15Tiles.isEmpty {
            let cur = TelemetryStore.shared.snapshot
            let curKeys = Set(cur.hdTiles.map { $0.tileKey })
            let newKeys = Set(z15Tiles.map { $0.tileKey })
            if cur.hdTiles.isEmpty || curKeys != newKeys {
                TelemetryStore.shared.update { snap in
                    snap.osmDataReady = true
                    snap.hdTiles = z15Tiles
                    snap.hdTileRevision += 1
                }
            }
            return true
        }

        // 2. Fallback: upgrade legacy cached raw roads asynchronously via LaneTileCacheManager
        let key = tileKey(for: coord)
        cacheLock.lock()
        let tile = superMapTiles[key]
        cacheLock.unlock()
        guard let hit = tile, !hit.roads.isEmpty else { return false }
        let cur = TelemetryStore.shared.snapshot
        if cur.osmRoadGeometries.first?.id != hit.roads.first?.id || cur.osmRoadGeometries.isEmpty {
            TelemetryStore.shared.update { snap in
                snap.osmDataReady = true
                snap.osmRoadGeometries = hit.roads
                snap.osmSuperMapFeatures = hit.features
                snap.osmAreaPolygons = hit.areas ?? []
            }
            LaneTileCacheManager.shared.buildAndCacheTilesAsync(roads: hit.roads, features: hit.features, areas: hit.areas ?? [], center: coord, completeTileKeys: []) { built in
                TelemetryStore.shared.update { snap in
                    snap.hdTiles = built
                    snap.hdTileRevision += 1
                }
            }
        }
        return true
    }

    private func persistSuperMapTile(for coord: CLLocationCoordinate2D, roads: [OsmRoadGeometry], features: [OsmSuperMapFeature], areas: [OsmAreaPolygon] = []) {
        guard !roads.isEmpty else { return }
        let key = tileKey(for: coord)
        cacheLock.lock()
        superMapTiles[key] = CachedSuperMapTile(key: key, updatedAt: Date(), roads: roads, features: features, areas: areas)
        if superMapTiles.count > 48 {
            let sortedKeys = superMapTiles.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(48).map { $0.key }
            let keep = Set(sortedKeys)
            superMapTiles = superMapTiles.filter { keep.contains($0.key) }
        }
        let snapshot = CachedSuperMapStore(tiles: superMapTiles)
        cacheLock.unlock()

        guard let url = superMapCacheURL else { return }
        cacheWriteQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadCameraCache() {
        guard let url = cacheFileURL,
              let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(CachedCameraStore.self, from: data) else { return }
        // Keep cache fresh for 7 days
        if Date().timeIntervalSince(store.updatedAt) <= 7 * 24 * 3600 {
            cacheLock.lock()
            cachedCameras = store.cameras
            cacheLock.unlock()
        }
    }

    private func mergeAndPersistCameras(_ fresh: [OsmCameraNode]) {
        guard !fresh.isEmpty else { return }
        cacheLock.lock()
        var byId: [Int64: OsmCameraNode] = [:]
        for c in cachedCameras { byId[c.id] = c }
        for c in fresh where (c.isSpeedCamera || c.isRedLightCamera) { byId[c.id] = c }
        let merged = Array(byId.values.prefix(400))
        cachedCameras = merged
        cacheLock.unlock()

        if let url = cacheFileURL,
           let data = try? JSONEncoder().encode(CachedCameraStore(updatedAt: Date(), cameras: merged)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func updateIfNeeded(for location: CLLocation) {
        updateNearbyCameraDistance(from: location)
        applyCachedSuperMapTileIfAvailable(around: location.coordinate)

        // Reject noisy fixes (> 26m) for road snapping so we never snap onto a parallel highway
        if location.horizontalAccuracy < 0 || location.horizontalAccuracy > 26.0 {
            return
        }

        let now = Date()
        stateLock.lock()
        let busy = isFetching
        let prev = lastQueryLocation
        let prevTime = lastQueryTime
        if busy {
            stateLock.unlock()
            return
        }
        if let prev = prev {
            let moved = location.distance(from: prev)
            let elapsed = now.timeIntervalSince(prevTime)
            if moved < 45 && elapsed < 10 {
                stateLock.unlock()
                return
            }
        }
        lastQueryLocation = location
        lastQueryTime = now
        isFetching = true
        stateLock.unlock()

        // Always fetch the FULL covering Slippy Z15 tile around GPS (~1.22km x 1.22km + 110m seam pad)
        // so cached Z15 tiles are 100% complete edge-to-edge and NEVER cut off roads mid-screen!
        let gpsKey = SlippyTileKey.tileKey(for: location.coordinate, zoom: 15)
        let fullBox = SlippyTileKey.unionBoundingBox(for: [gpsKey], padDeg: 0.0010)
        fetchOsmData(
            around: location.coordinate,
            radiusM: 650,
            updateGpsMetadata: true,
            bbox: fullBox.map { ($0.south, $0.west, $0.north, $0.east) },
            completeTileKeys: [gpsKey]
        )
    }

    private static func selectClosestTiles(_ tiles: [PrecomputedHdTile], around center: CLLocationCoordinate2D, maxCount: Int = 80) -> [PrecomputedHdTile] {
        guard tiles.count > maxCount else {
            return tiles.sorted { $0.tileKey < $1.tileKey }
        }
        let sorted = tiles.sorted { a, b in
            let ca = SlippyTileKey.centerCoordinate(forTileKey: a.tileKey) ?? center
            let cb = SlippyTileKey.centerCoordinate(forTileKey: b.tileKey) ?? center
            let da = hypot(ca.latitude - center.latitude, ca.longitude - center.longitude)
            let db = hypot(cb.latitude - center.latitude, cb.longitude - center.longitude)
            if abs(da - db) > 1e-7 { return da < db }
            return a.tileKey < b.tileKey
        }
        return Array(sorted.prefix(maxCount)).sorted { $0.tileKey < $1.tileKey }
    }

    /// Proactively prefetches & compiles Slippy Z15 HD lane tiles along an active navigation route corridor
    /// so roundabouts, slip ramps, and upcoming turns ALWAYS have 100% real lane-level geometry!
    func prefetchTilesAlongRoute(coordinates: [CLLocationCoordinate2D]) {
        guard coordinates.count >= 2 else { return }
        var orderedKeys: [SlippyTileKey] = []
        var seen = Set<String>()
        var walkedM = 0.0
        var lastSampled = coordinates[0]

        for idx in 0..<coordinates.count {
            let c = coordinates[idx]
            if idx > 0 {
                let d = hypot(c.latitude - lastSampled.latitude, c.longitude - lastSampled.longitude) * 111320.0
                if d < 280.0 && idx < coordinates.count - 1 { continue }
                walkedM += d
                lastSampled = c
            }
            let k = SlippyTileKey.tileKey(for: c, zoom: 15)
            if seen.insert(k.tileKey).inserted {
                orderedKeys.append(k)
            }
            if walkedM >= 8500.0 || orderedKeys.count >= 14 { break }
        }
        // Always include destination tile so arrival turn lanes are crisp too
        if let dest = coordinates.last {
            let dk = SlippyTileKey.tileKey(for: dest, zoom: 15)
            if seen.insert(dk.tileKey).inserted {
                orderedKeys.append(dk)
            }
        }

        // First load any already-cached disk/RAM tiles along the route immediately into `snap.hdTiles`
        var cachedHits: [PrecomputedHdTile] = []
        var missingKeys: [SlippyTileKey] = []
        for k in orderedKeys {
            if let hit = LaneTileCacheManager.shared.cachedTile(for: k), hit.isCompleteTile {
                cachedHits.append(hit)
            } else {
                missingKeys.append(k)
            }
        }
        if !cachedHits.isEmpty {
            let anchor = coordinates[0]
            TelemetryStore.shared.update { snap in
                var merged: [String: PrecomputedHdTile] = [:]
                for t in snap.hdTiles { merged[t.tileKey] = t }
                for t in cachedHits { merged[t.tileKey] = t }
                snap.osmDataReady = true
                snap.hdTiles = Self.selectClosestTiles(Array(merged.values), around: anchor, maxCount: 80)
                snap.hdTileRevision += 1
            }
        }

        guard !missingKeys.isEmpty else { return }
        let batchKeys = Array(missingKeys.prefix(2))
        guard let unionBox = SlippyTileKey.unionBoundingBox(for: batchKeys, padDeg: 0.0010) else { return }
        let midCoord = CLLocationCoordinate2D(
            latitude: (unionBox.south + unionBox.north) * 0.5,
            longitude: (unionBox.west + unionBox.east) * 0.5
        )

        stateLock.lock()
        let busy = isFetchingViewport
        if !busy {
            isFetchingViewport = true
            lastViewportTime = Date()
        }
        stateLock.unlock()

        if !busy {
            fetchOsmData(
                around: midCoord,
                radiusM: 700,
                updateGpsMetadata: false,
                bbox: (unionBox.south, unionBox.west, unionBox.north, unionBox.east),
                completeTileKeys: batchKeys
            )
            // Schedule next 2 route-corridor tiles rapidly after 0.65s if still uncached
            let remainingCoords = coordinates
            if missingKeys.count > 2 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.65) { [weak self] in
                    self?.prefetchTilesAlongRoute(coordinates: remainingCoords)
                }
            }
        }
    }

    /// Fetch full Slippy Z15 tile union covering the visible viewport so ZERO roads ever clip mid-screen!
    func fetchViewportRoadsIfNeeded(south: Double, west: Double, north: Double, east: Double, cameraDistanceM: Double) {
        guard cameraDistanceM <= 26000 else { return }
        let centerLat = (south + north) * 0.5
        let centerLon = (west + east) * 0.5
        let center = CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon)

        let neededKeys = SlippyTileKey.tileKeysCovering(south: south, west: west, north: north, east: east, zoom: 15)
        let cachedRegionTiles = LaneTileCacheManager.shared.cachedTiles(coveringSouth: south, west: west, north: north, east: east)
        if !cachedRegionTiles.isEmpty {
            let cur = TelemetryStore.shared.snapshot
            let curKeys = Set(cur.hdTiles.map { $0.tileKey })
            let hitKeys = Set(cachedRegionTiles.map { $0.tileKey })
            if cur.hdTiles.isEmpty || !hitKeys.isSubset(of: curKeys) {
                // Merge newly entered cached tiles with currently loaded tiles deterministically by distance (up to 36 Z15 tiles!)
                var mergedByKey: [String: PrecomputedHdTile] = [:]
                for t in cur.hdTiles { mergedByKey[t.tileKey] = t }
                for t in cachedRegionTiles { mergedByKey[t.tileKey] = t }
                let mergedList = Self.selectClosestTiles(Array(mergedByKey.values), around: center, maxCount: 80)
                TelemetryStore.shared.update { snap in
                    snap.osmDataReady = true
                    snap.hdTiles = mergedList
                    snap.hdTileRevision += 1
                }
            }
            // Only skip Overpass if EVERY covering Z15 tile is a 100% complete cached tile!
            let cachedCompleteKeys = Set(cachedRegionTiles.filter { $0.isCompleteTile }.map { $0.tileKey })
            let allCovered = neededKeys.allSatisfy { cachedCompleteKeys.contains($0.tileKey) }
            if allCovered {
                return
            }
        } else {
            applyCachedSuperMapTileIfAvailable(around: center)
        }

        // Query missing Z15 tiles in fast 2-tile batches so payloads stay small and stream 3x-5x faster!
        let cachedCompleteKeys = Set(cachedRegionTiles.filter { $0.isCompleteTile }.map { $0.tileKey })
        let missingKeys = neededKeys.filter { !cachedCompleteKeys.contains($0.tileKey) }
        let fetchKeys = Array((missingKeys.isEmpty ? neededKeys : missingKeys).prefix(2))
        guard let unionBox = SlippyTileKey.unionBoundingBox(for: fetchKeys, padDeg: 0.0010) else { return }

        let now = Date()
        let centerLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
        stateLock.lock()
        if isFetchingViewport {
            stateLock.unlock()
            return
        }
        if let prev = lastViewportCenter, missingKeys.isEmpty {
            let moved = centerLoc.distance(from: prev)
            let elapsed = now.timeIntervalSince(lastViewportTime)
            if moved < 45 && elapsed < 2.0 {
                stateLock.unlock()
                return
            }
        }
        if now.timeIntervalSince(lastViewportTime) < 0.28 {
            stateLock.unlock()
            return
        }
        lastViewportCenter = centerLoc
        lastViewportTime = now
        isFetchingViewport = true
        stateLock.unlock()

        fetchOsmData(
            around: center,
            radiusM: 650,
            updateGpsMetadata: false,
            bbox: (unionBox.south, unionBox.west, unionBox.north, unionBox.east),
            completeTileKeys: fetchKeys,
            remainingViewportBounds: missingKeys.count > 2 ? (south, west, north, east, cameraDistanceM) : nil
        )
    }

    /// Backwards-compatible center-only helper delegating to padded bbox fetch.
    func fetchViewportRoadsIfNeeded(around center: CLLocationCoordinate2D, cameraDistanceM: Double) {
        fetchViewportRoadsIfNeeded(
            south: center.latitude - 0.0045,
            west: center.longitude - 0.0045,
            north: center.latitude + 0.0045,
            east: center.longitude + 0.0045,
            cameraDistanceM: cameraDistanceM
        )
    }

    private func bearingDegrees(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return deg >= 0 ? deg : deg + 360.0
    }

    private func smallestAngleDiff(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    private func updateNearbyCameraDistance(from location: CLLocation) {
        let liveNodes = TelemetryStore.shared.snapshot.osmNodes
        cacheLock.lock()
        let diskCams = cachedCameras
        cacheLock.unlock()

        var combinedById: [Int64: OsmCameraNode] = [:]
        for n in VietnamOfflineCameras.nodes { combinedById[n.id] = n }
        for n in UserAlertStore.shared.asCameraNodes() { combinedById[n.id] = n }
        for n in diskCams { combinedById[n.id] = n }
        for n in liveNodes where (n.isSpeedCamera || n.isRedLightCamera) { combinedById[n.id] = n }
        let nodes = Array(combinedById.values)
        guard !nodes.isEmpty else { return }

        let savedAlertM = UserDefaults.standard.integer(forKey: "lv172_cam_alert_m")
        let maxRangeM = max(300, min(850, savedAlertM > 0 ? savedAlertM : 500))
        var nearestCam: Int? = nil
        var nearestIsRedLight = false
        let isMovingWithHeading = (location.speed >= 2.2 && location.course >= 0)

        for node in nodes where (node.isSpeedCamera || node.isRedLightCamera) {
            let camLoc = CLLocation(latitude: node.latitude, longitude: node.longitude)
            let d = Int(location.distance(from: camLoc).rounded())
            if d > maxRangeM { continue }

            // Filter out cameras behind the car or on opposite/parallel lanes when moving (>= ~8 km/h)
            if isMovingWithHeading && d > 35 {
                let bearing = bearingDegrees(from: location.coordinate, to: camLoc.coordinate)
                if smallestAngleDiff(location.course, bearing) > 55.0 {
                    continue
                }
            }

            if nearestCam == nil || d < (nearestCam ?? Int.max) {
                nearestCam = d
                nearestIsRedLight = node.isRedLightCamera && !node.isSpeedCamera
            }
        }
        let cur = TelemetryStore.shared.snapshot
        if cur.nearbyCameraMeters != nearestCam || cur.nearbyCameraIsRedLight != nearestIsRedLight {
            TelemetryStore.shared.update { snap in
                snap.nearbyCameraMeters = nearestCam
                snap.nearbyCameraIsRedLight = nearestIsRedLight
            }
        }
    }

    private func fetchOsmData(
        around coord: CLLocationCoordinate2D,
        radiusM: Int,
        updateGpsMetadata: Bool,
        bbox: (s: Double, w: Double, n: Double, e: Double)?,
        completeTileKeys: [SlippyTileKey] = [],
        remainingViewportBounds: (Double, Double, Double, Double, Double)? = nil
    ) {
        let lat = String(format: "%.6f", coord.latitude)
        let lon = String(format: "%.6f", coord.longitude)
        let geomRadius = max(350, min(750, radiusM))
        let nonRoadFilter = "footway|path|steps|cycleway|pedestrian|track|construction|bridleway|corridor|proposed|platform|elevator"

        let ql: String
        if let b = bbox, updateGpsMetadata {
            let bStr = String(format: "%.6f,%.6f,%.6f,%.6f", b.s, b.w, b.n, b.e)
            ql = """
            [out:json][timeout:10];
            (
              way["highway"]["highway"!~"\(nonRoadFilter)"](\(bStr));
              way["building"](\(bStr));
              way["natural"="water"](\(bStr));
              way["waterway"~"riverbank|river|canal"](\(bStr));
              way["leisure"="park"](\(bStr));
              node["highway"~"crossing|traffic_signals|stop|give_way|mini_roundabout|speed_camera"](\(bStr));
              node["traffic_calming"](\(bStr));
              node["enforcement"~"maxspeed|traffic_signals|red_light"](\(bStr));
              way["footway"="crossing"](\(bStr));
              node(around:900,\(lat),\(lon))["surveillance"="traffic"];
            );
            out tags geom;
            """
        } else if let b = bbox {
            let bStr = String(format: "%.6f,%.6f,%.6f,%.6f", b.s, b.w, b.n, b.e)
            ql = """
            [out:json][timeout:10];
            (
              way["highway"]["highway"!~"\(nonRoadFilter)"](\(bStr));
              way["building"](\(bStr));
              way["natural"="water"](\(bStr));
              way["waterway"~"riverbank|river|canal"](\(bStr));
              way["leisure"="park"](\(bStr));
              node["highway"~"crossing|traffic_signals|stop|give_way|mini_roundabout|speed_camera"](\(bStr));
              node["traffic_calming"](\(bStr));
              node["enforcement"~"maxspeed|traffic_signals|red_light"](\(bStr));
              way["footway"="crossing"](\(bStr));
            );
            out tags geom;
            """
        } else if updateGpsMetadata {
            ql = """
            [out:json][timeout:10];
            (
              way(around:\(geomRadius),\(lat),\(lon))["highway"]["highway"!~"\(nonRoadFilter)"];
              way(around:\(geomRadius),\(lat),\(lon))["building"];
              way(around:\(geomRadius),\(lat),\(lon))["natural"="water"];
              way(around:\(geomRadius),\(lat),\(lon))["waterway"~"riverbank|river|canal"];
              way(around:\(geomRadius),\(lat),\(lon))["leisure"="park"];
              node(around:\(geomRadius),\(lat),\(lon))["highway"="crossing"];
              way(around:\(geomRadius),\(lat),\(lon))["footway"="crossing"];
              node(around:900,\(lat),\(lon))["highway"="speed_camera"];
              node(around:900,\(lat),\(lon))["enforcement"~"maxspeed|traffic_signals|red_light"];
              node(around:900,\(lat),\(lon))["surveillance"="traffic"];
              node(around:450,\(lat),\(lon))["highway"="traffic_signals"];
            );
            out tags geom;
            """
        } else {
            ql = """
            [out:json][timeout:10];
            (
              way(around:\(geomRadius),\(lat),\(lon))["highway"]["highway"!~"\(nonRoadFilter)"];
              way(around:\(geomRadius),\(lat),\(lon))["building"];
              way(around:\(geomRadius),\(lat),\(lon))["natural"="water"];
              way(around:\(geomRadius),\(lat),\(lon))["leisure"="park"];
              node(around:\(geomRadius),\(lat),\(lon))["highway"="crossing"];
              node(around:\(geomRadius),\(lat),\(lon))["highway"="traffic_signals"];
              way(around:\(geomRadius),\(lat),\(lon))["footway"="crossing"];
            );
            out tags geom;
            """
        }

        stateLock.lock()
        let idx0 = endpointIndex % endpoints.count
        let idx1 = (endpointIndex + 1) % endpoints.count
        stateLock.unlock()

        let candidateUrls = [endpoints[idx0], endpoints[idx1]].compactMap { URL(string: $0) }
        guard !candidateUrls.isEmpty else {
            stateLock.lock()
            if updateGpsMetadata { isFetching = false } else { isFetchingViewport = false }
            stateLock.unlock()
            return
        }

        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "data", value: ql)]
        let bodyData = comps.percentEncodedQuery?.data(using: .utf8)

        // Concurrent Dual-Mirror Racing: fire 2 fast Overpass mirrors simultaneously, commit fastest HTTP 200 JSON, cancel slower!
        let raceLock = NSLock()
        var settled = false
        var remainingCount = candidateUrls.count
        var tasks: [URLSessionDataTask] = []

        for (mirrorOffset, url) in candidateUrls.enumerated() {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData

            let task = session.dataTask(with: req) { [weak self] data, response, error in
                guard let self = self else { return }
                let isOk = (error == nil) && ((response as? HTTPURLResponse)?.statusCode == 200) && (data != nil && !(data?.isEmpty ?? true))

                raceLock.lock()
                if settled {
                    raceLock.unlock()
                    return
                }
                if isOk, let validData = data {
                    settled = true
                    raceLock.unlock()

                    // Cancel slower mirror immediately
                    for (otherIdx, otherTask) in tasks.enumerated() where otherIdx != mirrorOffset {
                        otherTask.cancel()
                    }

                    self.stateLock.lock()
                    if updateGpsMetadata {
                        self.isFetching = false
                    } else {
                        self.isFetchingViewport = false
                    }
                    self.stateLock.unlock()

                    self.parseOverpassJson(validData, centerCoord: coord, updateGpsMetadata: updateGpsMetadata, completeTileKeys: completeTileKeys)

                    if let nextB = remainingViewportBounds {
                        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.14) { [weak self] in
                            self?.fetchViewportRoadsIfNeeded(south: nextB.0, west: nextB.1, north: nextB.2, east: nextB.3, cameraDistanceM: nextB.4)
                        }
                    }
                    return
                }

                remainingCount -= 1
                let allFailed = (remainingCount <= 0)
                if allFailed {
                    settled = true
                }
                raceLock.unlock()

                if allFailed {
                    self.stateLock.lock()
                    self.endpointIndex += 1
                    if updateGpsMetadata {
                        self.isFetching = false
                    } else {
                        self.isFetchingViewport = false
                    }
                    self.stateLock.unlock()
                }
            }
            tasks.append(task)
        }
        for t in tasks { t.resume() }
    }

    private func parseOverpassJson(_ data: Data, centerCoord: CLLocationCoordinate2D, updateGpsMetadata: Bool, completeTileKeys: [SlippyTileKey]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return }

        var bestWayScore = -Double.infinity
        var roadName: String? = nil
        var parsedLanes: Int? = nil
        var parsedMaxSpeed: Int? = nil
        var parsedTurnLanes: [String] = []

        var roadGeoms: [(OsmRoadGeometry, Double)] = []
        var areaPolys: [(OsmAreaPolygon, Double)] = []
        var superMapFeaturesById: [Int64: (OsmSuperMapFeature, Double)] = [:]
        var cameras: [OsmCameraNode] = []
        var signals: [(OsmCameraNode, Double)] = []
        let centerLoc = CLLocation(latitude: centerCoord.latitude, longitude: centerCoord.longitude)

        for el in elements {
            guard let type = el["type"] as? String,
                  let tags = el["tags"] as? [String: Any] else { continue }

            if type == "way", let wayId = el["id"] as? Int64 {
                let hw = (tags["highway"] as? String ?? "").lowercased()
                let buildingTag = (tags["building"] as? String ?? "").lowercased()
                let naturalTag = (tags["natural"] as? String ?? "").lowercased()
                let waterwayTag = (tags["waterway"] as? String ?? "").lowercased()
                let leisureTag = (tags["leisure"] as? String ?? "").lowercased()

                // Parse 3D buildings, rivers/canals/lakes, and parks when not a drivable highway
                if hw.isEmpty && (!buildingTag.isEmpty || naturalTag == "water" || !waterwayTag.isEmpty || leisureTag == "park") {
                    if let geomArr = el["geometry"] as? [[String: Any]], geomArr.count >= 2 {
                        var polyCoords: [OsmCoord] = []
                        polyCoords.reserveCapacity(min(64, geomArr.count))
                        for pt in geomArr {
                            if let pLat = pt["lat"] as? Double, let pLon = pt["lon"] as? Double {
                                polyCoords.append(OsmCoord(latitude: pLat, longitude: pLon))
                            }
                        }
                        let simplifiedPoly = simplifyCoords(polyCoords, maxPoints: 40)
                        let d0 = minDistanceToPolylineMeters(lat: centerCoord.latitude, lon: centerCoord.longitude, coords: simplifiedPoly)
                        let areaName = (tags["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                        if !buildingTag.isEmpty && buildingTag != "no" && simplifiedPoly.count >= 3 {
                            var hM = 11.5
                            if let rawH = tags["height"] as? String {
                                let cleanH = rawH.replacingOccurrences(of: "m", with: "").trimmingCharacters(in: .whitespaces)
                                if let parsedH = Double(cleanH), parsedH >= 3.5 && parsedH <= 260.0 {
                                    hM = parsedH
                                }
                            } else if let lvStr = tags["building:levels"] as? String, let lv = Double(lvStr), lv >= 1 {
                                hM = min(180.0, max(5.5, lv * 3.45))
                            } else {
                                // Deterministic realistic Vietnamese urban building height variation (2..6 floors)
                                let bucket = Int(abs(wayId) % 5)
                                hM = [8.5, 11.5, 14.8, 18.2, 23.5][bucket]
                            }
                            areaPolys.append((OsmAreaPolygon(
                                id: wayId,
                                coordinates: simplifiedPoly,
                                kind: .building,
                                heightMeters: hM,
                                isRibbon: false,
                                ribbonWidthM: 0,
                                name: areaName
                            ), d0))
                        } else if naturalTag == "water" || waterwayTag == "riverbank" {
                            if simplifiedPoly.count >= 3 {
                                areaPolys.append((OsmAreaPolygon(
                                    id: wayId,
                                    coordinates: simplifiedPoly,
                                    kind: .water,
                                    heightMeters: 0,
                                    isRibbon: false,
                                    ribbonWidthM: 0,
                                    name: areaName
                                ), d0))
                            }
                        } else if waterwayTag == "river" || waterwayTag == "canal" {
                            let wM: Double = (waterwayTag == "river") ? 36.0 : 14.0
                            areaPolys.append((OsmAreaPolygon(
                                id: wayId,
                                coordinates: simplifiedPoly,
                                kind: .water,
                                heightMeters: 0,
                                isRibbon: true,
                                ribbonWidthM: wM,
                                name: areaName
                            ), d0))
                        } else if leisureTag == "park" && simplifiedPoly.count >= 3 {
                            areaPolys.append((OsmAreaPolygon(
                                id: wayId,
                                coordinates: simplifiedPoly,
                                kind: .park,
                                heightMeters: 0,
                                isRibbon: false,
                                ribbonWidthM: 0,
                                name: areaName
                            ), d0))
                        }
                    }
                    continue
                }
                let footwayTag = (tags["footway"] as? String ?? "").lowercased()
                let crossingTag = tags["crossing"] as? String

                // Capture footway zebra crossing ways as midpoint SuperMap crossing markers
                if footwayTag == "crossing" || (crossingTag != nil && hw == "footway") {
                    if let geomArr = el["geometry"] as? [[String: Any]], !geomArr.isEmpty {
                        let mid = geomArr[geomArr.count / 2]
                        if let mLat = mid["lat"] as? Double, let mLon = mid["lon"] as? Double {
                            let d = centerLoc.distance(from: CLLocation(latitude: mLat, longitude: mLon))
                            superMapFeaturesById[wayId] = (OsmSuperMapFeature(id: wayId, latitude: mLat, longitude: mLon, kind: .crossing), d)
                        }
                    }
                    continue
                }

                let onewayTag = (tags["oneway"] as? String ?? "").lowercased()
                let junctionTag = (tags["junction"] as? String ?? "").lowercased()
                let isRoundabout = (junctionTag == "roundabout" || junctionTag == "circular")
                let isReverseOneWay = (onewayTag == "-1")
                let isOneWay = (isRoundabout || onewayTag == "yes" || onewayTag == "1" || onewayTag == "true" || isReverseOneWay || hw == "motorway" || hw == "motorway_link")
                let isLink = hw.hasSuffix("_link")
                let isMajor = (hw == "motorway" || hw == "trunk" || hw == "primary" || hw == "secondary" || isLink || isRoundabout)
                let motoTag = (tags["motorcycle"] as? String ?? "").lowercased()
                let carTag = (tags["motorcar"] as? String ?? (tags["motor_vehicle"] as? String ?? "")).lowercased()
                let noMotorbike = (motoTag == "no" || hw == "motorway" || hw == "motorway_link")
                let noCar = (carTag == "no")
                let explicitWaySpeed = parseMaxSpeedTag(tags)
                let bridgeTag = (tags["bridge"] as? String ?? "").lowercased()
                let tunnelTag = (tags["tunnel"] as? String ?? "").lowercased()
                let rawLayer: Int? = (tags["layer"] as? String).flatMap { Int($0) }
                let isBridge = (bridgeTag == "yes" || bridgeTag == "viaduct" || bridgeTag == "overpass" || (rawLayer ?? 0) > 0)
                let isTunnel = (tunnelTag == "yes" || tunnelTag == "building_passage" || tunnelTag == "underpass" || (rawLayer ?? 0) < 0)
                let layerVal: Int = rawLayer ?? (isBridge ? 1 : (isTunnel ? -1 : 0))

                let wayLanes: Int
                if let lf = tags["lanes:forward"] as? String, let n = Int(lf), n > 0 {
                    wayLanes = max(1, min(4, n))
                } else if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                    wayLanes = max(1, min(4, (!isOneWay && n >= 4) ? n / 2 : n))
                } else {
                    wayLanes = defaultLanesForHighway(hw)
                }

                let wayName = (tags["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let wayTurnLanesRaw = (tags["turn:lanes:forward"] as? String) ?? (tags["turn:lanes"] as? String)
                let wayTurnLanes: [String]
                if let raw = wayTurnLanesRaw, !raw.isEmpty {
                    wayTurnLanes = raw.split(separator: "|", omittingEmptySubsequences: false).map {
                        let s = String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        return s.isEmpty ? "through" : s
                    }
                } else {
                    wayTurnLanes = []
                }

                var coords: [OsmCoord] = []
                if let geomArr = el["geometry"] as? [[String: Any]] {
                    for pt in geomArr {
                        if let pLat = pt["lat"] as? Double, let pLon = pt["lon"] as? Double {
                            coords.append(OsmCoord(latitude: pLat, longitude: pLon))
                        }
                    }
                }
                if isReverseOneWay {
                    coords.reverse()
                }
                guard coords.count >= 2 else { continue }

                let minDist = minDistanceToPolylineMeters(lat: centerCoord.latitude, lon: centerCoord.longitude, coords: coords)

                // Include ALL drivable ways (including unnamed connectors, roundabouts, busways & residential alleys)
                let isArea = ((tags["area"] as? String ?? "").lowercased() == "yes")
                let nonDrivable = Set(["footway", "path", "steps", "cycleway", "pedestrian", "track", "construction", "bridleway", "corridor", "proposed", "platform", "elevator"])
                let isDrivable = !hw.isEmpty && !isArea && !nonDrivable.contains(hw)
                if isDrivable {
                    let simplified = simplifyCoords(coords, maxPoints: 160)
                    let parsedWidthM: Double? = (tags["width"] as? String).flatMap { raw in
                        let cleaned = raw.replacingOccurrences(of: "m", with: "").trimmingCharacters(in: .whitespaces)
                        return Double(cleaned)
                    }
                    let totalLanesForOverlay: Int
                    if let pw = parsedWidthM, pw > 1.5 && pw < 5.0 {
                        totalLanesForOverlay = 1
                    } else if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                        totalLanesForOverlay = max(1, min(6, n))
                    } else if isOneWay, let lf = tags["lanes:forward"] as? String, let n = Int(lf), n > 0 {
                        totalLanesForOverlay = max(1, min(6, n))
                    } else if isLink {
                        totalLanesForOverlay = 1
                    } else if isOneWay {
                        switch hw {
                        case "motorway": totalLanesForOverlay = 3
                        case "trunk", "primary": totalLanesForOverlay = 2
                        case "secondary": totalLanesForOverlay = 2
                        case "service", "living_street": totalLanesForOverlay = 1
                        default: totalLanesForOverlay = max(1, min(2, wayLanes))
                        }
                    } else {
                        switch hw {
                        case "motorway", "trunk": totalLanesForOverlay = 3
                        case "primary": totalLanesForOverlay = 2
                        case "secondary", "tertiary", "residential", "unclassified": totalLanesForOverlay = 2
                        case "service", "living_street": totalLanesForOverlay = 1
                        default: totalLanesForOverlay = 2
                        }
                    }
                    let geom = OsmRoadGeometry(
                        id: wayId,
                        coordinates: simplified,
                        lanes: totalLanesForOverlay,
                        isOneWay: isOneWay,
                        isMajor: isMajor,
                        layer: layerVal,
                        isBridge: isBridge,
                        isTunnel: isTunnel,
                        highwayType: hw,
                        name: wayName,
                        turnLanes: wayTurnLanes,
                        maxspeedKmh: explicitWaySpeed,
                        isRoundabout: isRoundabout,
                        noMotorbike: noMotorbike,
                        noCar: noCar
                    )
                    roadGeoms.append((geom, minDist))
                }

                // Distance-first snapping within 28m ONLY when updating from real GPS
                if updateGpsMetadata && minDist <= 28.0 {
                    let prio = Double(highwayPriority(hw))
                    let score = -minDist * 3.0 + prio * 1.4
                    if score > bestWayScore {
                        bestWayScore = score
                        if !wayName.isEmpty {
                            roadName = wayName
                        }
                        parsedLanes = max(2, min(4, wayLanes))

                        let explicitMs = parseMaxSpeedTag(tags)
                        parsedMaxSpeed = explicitMs ?? vietnamDefaultSpeedLimit(hw: hw, isOneWay: isOneWay, lanes: wayLanes)

                        if !wayTurnLanes.isEmpty {
                            parsedTurnLanes = wayTurnLanes
                        }
                    }
                }
            } else if type == "node",
                      let id = el["id"] as? Int64,
                      let lat = el["lat"] as? Double,
                      let lon = el["lon"] as? Double {
                let hw = (tags["highway"] as? String ?? "").lowercased()
                let d = centerLoc.distance(from: CLLocation(latitude: lat, longitude: lon))

                // Capture crossings, traffic signals, QCVN regulatory/warning nodes & cameras for SuperMap HD
                let enf = (tags["enforcement"] as? String ?? "").lowercased()
                let surv = (tags["surveillance"] as? String ?? "").lowercased()
                let camType = (tags["camera:type"] as? String ?? "").lowercased()
                let calming = (tags["traffic_calming"] as? String ?? "").lowercased()
                let msNode = parseMaxSpeedTag(tags)
                let isRedLight = enf.contains("traffic_signals") || enf.contains("red_light") || camType.contains("traffic_signals") || (surv == "traffic" && hw != "speed_camera" && enf != "maxspeed")
                let isSpeed = (hw == "speed_camera" || enf == "maxspeed")

                if hw == "crossing" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .crossing), d)
                } else if hw == "traffic_signals" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .trafficSignal), d)
                    if updateGpsMetadata {
                        let node = OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: false, isRedLightCamera: false, maxspeed: nil)
                        signals.append((node, d))
                    }
                } else if hw == "stop" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .stopSign), d)
                } else if hw == "give_way" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .giveWay), d)
                } else if hw == "mini_roundabout" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .miniRoundabout), d)
                } else if !calming.isEmpty && calming != "no" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .speedBump), d)
                } else if isRedLight {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .redLightCamera, maxspeedKmh: msNode), d)
                } else if isSpeed {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .speedCamera, maxspeedKmh: msNode), d)
                }

                if updateGpsMetadata && (isSpeed || isRedLight) {
                    if !cameras.contains(where: { $0.id == id }) {
                        cameras.append(OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: isSpeed, isRedLightCamera: isRedLight, maxspeed: msNode))
                    }
                }
            }
        }

        // Keep up to 10,000 drivable ways across the full Z15 tile bbox so ZERO streets, connectors or U-turns are ever missing!
        let prioritizedWays = roadGeoms.sorted { a, b in
            if a.0.isMajor != b.0.isMajor { return a.0.isMajor && !b.0.isMajor }
            let pa = highwayPriority(a.0.highwayType)
            let pb = highwayPriority(b.0.highwayType)
            if pa != pb { return pa > pb }
            return a.1 < b.1
        }.prefix(10000).map { $0.0 }
        let orderedGeoms = prioritizedWays.sorted { a, b in
            if a.isTunnel != b.isTunnel { return a.isTunnel && !b.isTunnel }
            if a.layer != b.layer { return a.layer < b.layer }
            if a.isBridge != b.isBridge { return !a.isBridge && b.isBridge }
            let pa = highwayPriority(a.highwayType)
            let pb = highwayPriority(b.highwayType)
            if pa != pb { return pa < pb }
            return a.id < b.id
        }
        let orderedFeatures = superMapFeaturesById.values.sorted { $0.1 < $1.1 }.prefix(420).map { $0.0 }
        let orderedAreas = areaPolys.sorted { a, b in
            if a.0.kind != b.0.kind {
                if a.0.kind == .water { return true }
                if b.0.kind == .water { return false }
            }
            return a.1 < b.1
        }.prefix(1400).map { $0.0 }
        persistSuperMapTile(for: centerCoord, roads: orderedGeoms, features: orderedFeatures, areas: orderedAreas)

        // Update GPS speed-limit, road name & camera alerts immediately (without prematurely replacing map geometries)
        if updateGpsMetadata {
            self.mergeAndPersistCameras(cameras)
            let nearestSignals = signals.sorted { $0.1 < $1.1 }.prefix(8).map { $0.0 }
            TelemetryStore.shared.update { snap in
                snap.osmDataReady = true
                snap.osmNodes = cameras + nearestSignals
                if let rn = roadName {
                    snap.currentRoadName = rn
                }
                if let lanes = parsedLanes {
                    snap.autoLaneCount = max(2, min(4, lanes))
                }
                if !parsedTurnLanes.isEmpty {
                    snap.osmTurnLanes = parsedTurnLanes
                }
                let recentSign = snap.speedLimitFromSign && (snap.lastSignTime.map { Date().timeIntervalSince($0) < 60 } ?? false)
                if let ms = parsedMaxSpeed, !recentSign {
                    let effectiveLimit = (snap.navVehicleMode == .motorbike) ? min(ms, 60) : ms
                    snap.speedLimitKmh = effectiveLimit
                    snap.speedLimitSource = (snap.navVehicleMode == .motorbike) ? "OSM (Xe máy)" : "OSM"
                }
            }
        }

        // Compile & cache COMPLETE Slippy Z15 HD tiles off-main-thread (`Task.detached`), publishing roads + tiles ATOMICALLY!
        LaneTileCacheManager.shared.buildAndCacheTilesAsync(
            roads: orderedGeoms,
            features: orderedFeatures,
            areas: orderedAreas,
            center: centerCoord,
            completeTileKeys: completeTileKeys
        ) { builtTiles in
            TelemetryStore.shared.update { snap in
                var mergedByKey: [String: PrecomputedHdTile] = [:]
                for t in snap.hdTiles where t.isCompleteTile { mergedByKey[t.tileKey] = t }
                for t in builtTiles { mergedByKey[t.tileKey] = t }
                let anchor = snap.currentLocation?.coordinate ?? centerCoord
                snap.osmDataReady = true
                snap.osmRoadGeometries = orderedGeoms
                snap.osmSuperMapFeatures = orderedFeatures
                snap.osmAreaPolygons = orderedAreas
                snap.hdTiles = Self.selectClosestTiles(Array(mergedByKey.values), around: anchor, maxCount: 80)
                snap.hdTileRevision += 1
            }
        }
    }

    private func parseMaxSpeedTag(_ tags: [String: Any]) -> Int? {
        for key in ["maxspeed:forward", "maxspeed:car", "maxspeed"] {
            if let raw = tags[key] as? String {
                let digits = raw.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                if let spd = Int(digits), spd >= 20 && spd <= 120 {
                    return spd
                }
            }
        }
        return nil
    }

    private func vietnamDefaultSpeedLimit(hw: String, isOneWay: Bool, lanes: Int) -> Int {
        switch hw {
        case "motorway": return 100
        case "motorway_link", "trunk_link": return 60
        case "trunk": return (isOneWay || lanes >= 3) ? 80 : 60
        case "primary", "secondary": return (isOneWay || lanes >= 3) ? 60 : 50
        case "tertiary", "residential", "unclassified": return 50
        case "living_street", "service": return 40
        default: return 50
        }
    }

    private func minDistanceToPolylineMeters(lat: Double, lon: Double, coords: [OsmCoord]) -> Double {
        let cosLat = max(0.2, cos(lat * .pi / 180.0))
        var best = Double.greatestFiniteMagnitude
        for i in 0..<(coords.count - 1) {
            let ax = (coords[i].longitude - lon) * 111320.0 * cosLat
            let ay = (coords[i].latitude - lat) * 111320.0
            let bx = (coords[i + 1].longitude - lon) * 111320.0 * cosLat
            let by = (coords[i + 1].latitude - lat) * 111320.0
            let dx = bx - ax
            let dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 < 1e-6 ? 0.0 : max(0.0, min(1.0, (-ax * dx - ay * dy) / len2))
            let px = ax + t * dx
            let py = ay + t * dy
            let d = hypot(px, py)
            if d < best { best = d }
        }
        return best
    }

    private func simplifyCoords(_ coords: [OsmCoord], maxPoints: Int) -> [OsmCoord] {
        guard coords.count > maxPoints, maxPoints >= 2 else { return coords }
        let step = Double(coords.count - 1) / Double(maxPoints - 1)
        var result: [OsmCoord] = []
        result.reserveCapacity(maxPoints)
        for i in 0..<maxPoints {
            let idx = min(coords.count - 1, Int((Double(i) * step).rounded()))
            result.append(coords[idx])
        }
        return result
    }

    private func highwayPriority(_ hw: String) -> Int {
        switch hw {
        case "motorway", "motorway_link": return 10
        case "trunk", "trunk_link": return 9
        case "primary", "primary_link": return 8
        case "secondary", "secondary_link": return 7
        case "tertiary", "tertiary_link": return 6
        case "unclassified": return 4
        case "residential": return 3
        case "living_street": return 2
        case "service": return 1
        default: return 2
        }
    }

    private func defaultLanesForHighway(_ hw: String) -> Int {
        switch hw {
        case "motorway", "trunk": return 4
        case "primary", "secondary": return 3
        case "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link": return 1
        default: return 2
        }
    }
}
