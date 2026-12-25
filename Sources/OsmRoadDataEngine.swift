import Foundation
import CoreLocation

/// High-Precision OpenStreetMap Road Metadata & Ultra-Detailed Lane-Geometry Engine (v1.5.5).
/// - Strict <= 26m GPS accuracy gate & 28m perpendicular segment-distance road snapping for speed limits
/// - Dedicated viewport geometry fetcher for razor-sharp intersections, ramps, curves, and overpasses
/// - Layer-aware sorting (underpass -> ground -> bridge/overpass) with up to 80 vertices per curve
final class OsmRoadDataEngine {

    static let shared = OsmRoadDataEngine()

    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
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
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/3.4.0 (iOS)"]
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
            }
            LaneTileCacheManager.shared.buildAndCacheTilesAsync(roads: hit.roads, features: hit.features, center: coord) { built in
                TelemetryStore.shared.update { snap in
                    snap.hdTiles = built
                    snap.hdTileRevision += 1
                }
            }
        }
        return true
    }

    private func persistSuperMapTile(for coord: CLLocationCoordinate2D, roads: [OsmRoadGeometry], features: [OsmSuperMapFeature]) {
        guard !roads.isEmpty else { return }
        let key = tileKey(for: coord)
        cacheLock.lock()
        superMapTiles[key] = CachedSuperMapTile(key: key, updatedAt: Date(), roads: roads, features: features)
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
        fetchOsmData(around: location.coordinate, radiusM: 450, updateGpsMetadata: true, bbox: nil)
    }

    /// Fetch full padded viewport bbox so roads NEVER clip mid-screen on any edge!
    func fetchViewportRoadsIfNeeded(south: Double, west: Double, north: Double, east: Double, cameraDistanceM: Double) {
        guard cameraDistanceM <= 1800 else { return }
        let centerLat = (south + north) * 0.5
        let centerLon = (west + east) * 0.5
        let center = CLLocationCoordinate2D(latitude: centerLat, longitude: centerLon)

        // Serve cached Slippy Z15 tiles covering the visible viewport immediately (0ms pan/zoom latency!)
        let neededKeys = SlippyTileKey.tileKeysCovering(south: south, west: west, north: north, east: east, zoom: 15)
        let cachedRegionTiles = LaneTileCacheManager.shared.cachedTiles(coveringSouth: south, west: west, north: north, east: east)
        if !cachedRegionTiles.isEmpty {
            let cur = TelemetryStore.shared.snapshot
            let curKeys = Set(cur.hdTiles.map { $0.tileKey })
            let hitKeys = Set(cachedRegionTiles.map { $0.tileKey })
            if cur.hdTiles.isEmpty || !hitKeys.isSubset(of: curKeys) {
                TelemetryStore.shared.update { snap in
                    snap.osmDataReady = true
                    snap.hdTiles = cachedRegionTiles
                    snap.hdTileRevision += 1
                }
            }
            // If every Slippy Z15 tile covering this viewport is already cached, skip redundant Overpass fetch!
            if cachedRegionTiles.count >= neededKeys.count {
                return
            }
        } else {
            applyCachedSuperMapTileIfAvailable(around: center)
        }

        let latPad = min(0.006, max(0.0022, (north - south) * 0.55))
        let lonPad = min(0.006, max(0.0022, (east - west) * 0.55))
        let halfLat = min(0.0085, (north - south) * 0.5 + latPad)
        let halfLon = min(0.0085, (east - west) * 0.5 + lonPad)
        let pS = centerLat - halfLat
        let pN = centerLat + halfLat
        let pW = centerLon - halfLon
        let pE = centerLon + halfLon

        let now = Date()
        let centerLoc = CLLocation(latitude: center.latitude, longitude: center.longitude)
        stateLock.lock()
        if isFetchingViewport || isFetching {
            stateLock.unlock()
            return
        }
        if let prev = lastViewportCenter {
            let moved = centerLoc.distance(from: prev)
            let elapsed = now.timeIntervalSince(lastViewportTime)
            if moved < 45 && elapsed < 2.2 {
                stateLock.unlock()
                return
            }
        }
        if now.timeIntervalSince(lastViewportTime) < 1.6 {
            stateLock.unlock()
            return
        }
        lastViewportCenter = centerLoc
        lastViewportTime = now
        isFetchingViewport = true
        stateLock.unlock()

        fetchOsmData(around: center, radiusM: 450, updateGpsMetadata: false, bbox: (pS, pW, pN, pE))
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

    private func fetchOsmData(around coord: CLLocationCoordinate2D, radiusM: Int, updateGpsMetadata: Bool, bbox: (s: Double, w: Double, n: Double, e: Double)?) {
        let lat = String(format: "%.6f", coord.latitude)
        let lon = String(format: "%.6f", coord.longitude)
        let geomRadius = max(220, min(520, radiusM))

        let ql: String
        if let b = bbox, !updateGpsMetadata {
            let bStr = String(format: "%.6f,%.6f,%.6f,%.6f", b.s, b.w, b.n, b.e)
            ql = """
            [out:json][timeout:9];
            (
              way["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian|track|construction|bridleway|corridor|proposed"](\(bStr));
              node["highway"="crossing"](\(bStr));
              node["highway"="traffic_signals"](\(bStr));
              way["footway"="crossing"](\(bStr));
            );
            out tags geom;
            """
        } else if updateGpsMetadata {
            ql = """
            [out:json][timeout:9];
            (
              way(around:\(geomRadius),\(lat),\(lon))["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian|track|construction|bridleway|corridor|proposed"];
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
            [out:json][timeout:9];
            (
              way(around:\(geomRadius),\(lat),\(lon))["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian|track|construction|bridleway|corridor|proposed"];
              node(around:\(geomRadius),\(lat),\(lon))["highway"="crossing"];
              node(around:\(geomRadius),\(lat),\(lon))["highway"="traffic_signals"];
              way(around:\(geomRadius),\(lat),\(lon))["footway"="crossing"];
            );
            out tags geom;
            """
        }

        stateLock.lock()
        let urlStr = endpoints[endpointIndex % endpoints.count]
        stateLock.unlock()

        guard let url = URL(string: urlStr) else {
            stateLock.lock()
            if updateGpsMetadata { isFetching = false } else { isFetchingViewport = false }
            stateLock.unlock()
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "data", value: ql)]
        req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            defer {
                self.stateLock.lock()
                if updateGpsMetadata {
                    self.isFetching = false
                } else {
                    self.isFetchingViewport = false
                }
                self.stateLock.unlock()
            }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                self.stateLock.lock()
                self.endpointIndex += 1
                self.stateLock.unlock()
                return
            }
            guard error == nil, let data = data else {
                self.stateLock.lock()
                self.endpointIndex += 1
                self.stateLock.unlock()
                return
            }
            self.parseOverpassJson(data, centerCoord: coord, updateGpsMetadata: updateGpsMetadata)
        }.resume()
    }

    private func parseOverpassJson(_ data: Data, centerCoord: CLLocationCoordinate2D, updateGpsMetadata: Bool) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return }

        var bestWayScore = -Double.infinity
        var roadName: String? = nil
        var parsedLanes: Int? = nil
        var parsedMaxSpeed: Int? = nil
        var parsedTurnLanes: [String] = []

        var roadGeoms: [(OsmRoadGeometry, Double)] = []
        var superMapFeaturesById: [Int64: (OsmSuperMapFeature, Double)] = [:]
        var cameras: [OsmCameraNode] = []
        var signals: [(OsmCameraNode, Double)] = []
        let centerLoc = CLLocation(latitude: centerCoord.latitude, longitude: centerCoord.longitude)

        for el in elements {
            guard let type = el["type"] as? String,
                  let tags = el["tags"] as? [String: Any] else { continue }

            if type == "way", let wayId = el["id"] as? Int64 {
                let hw = (tags["highway"] as? String ?? "").lowercased()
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
                let isReverseOneWay = (onewayTag == "-1")
                let isOneWay = (onewayTag == "yes" || onewayTag == "1" || onewayTag == "true" || isReverseOneWay || hw == "motorway" || hw == "motorway_link")
                let isLink = hw.hasSuffix("_link")
                let isMajor = (hw == "motorway" || hw == "trunk" || hw == "primary" || hw == "secondary" || isLink)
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

                // Include ALL drivable ways for seamless GOFA SuperMap HD junctions & yellow-dashed side roads
                let isDrivable = hw == "motorway" || hw == "trunk" || hw == "primary" || hw == "secondary"
                    || hw == "tertiary" || hw == "unclassified" || hw == "residential" || hw == "living_street"
                    || hw == "service" || isLink || isBridge || isTunnel
                if isDrivable {
                    let simplified = simplifyCoords(coords, maxPoints: 80)
                    let totalLanesForOverlay: Int
                    if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                        totalLanesForOverlay = max(1, min(6, n))
                    } else if isOneWay, let lf = tags["lanes:forward"] as? String, let n = Int(lf), n > 0 {
                        totalLanesForOverlay = max(1, min(6, n))
                    } else if isLink {
                        totalLanesForOverlay = isOneWay ? max(1, min(2, wayLanes)) : 2
                    } else if isOneWay {
                        switch hw {
                        case "motorway", "trunk": totalLanesForOverlay = 3
                        case "primary", "secondary": totalLanesForOverlay = 2
                        default: totalLanesForOverlay = max(1, min(3, wayLanes))
                        }
                    } else {
                        switch hw {
                        case "motorway", "trunk": totalLanesForOverlay = 4
                        case "primary", "secondary": totalLanesForOverlay = 2
                        case "service": totalLanesForOverlay = 1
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
                        turnLanes: wayTurnLanes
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

                // Capture crossings & traffic signals for SuperMap HD in both GPS and viewport queries
                if hw == "crossing" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .crossing), d)
                } else if hw == "traffic_signals" {
                    superMapFeaturesById[id] = (OsmSuperMapFeature(id: id, latitude: lat, longitude: lon, kind: .trafficSignal), d)
                    if updateGpsMetadata {
                        let node = OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: false, isRedLightCamera: false, maxspeed: nil)
                        signals.append((node, d))
                    }
                }

                if updateGpsMetadata {
                    let enf = (tags["enforcement"] as? String ?? "").lowercased()
                    let surv = (tags["surveillance"] as? String ?? "").lowercased()
                    let camType = (tags["camera:type"] as? String ?? "").lowercased()
                    let msStr = tags["maxspeed"] as? String
                    let ms = msStr.flatMap { Int($0.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) }

                    let isRedLight = enf.contains("traffic_signals") || enf.contains("red_light") || camType.contains("traffic_signals") || (surv == "traffic" && hw != "speed_camera" && enf != "maxspeed")
                    let isSpeed = (hw == "speed_camera" || enf == "maxspeed")

                    if isSpeed || isRedLight {
                        if !cameras.contains(where: { $0.id == id }) {
                            cameras.append(OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: isSpeed, isRedLightCamera: isRedLight, maxspeed: ms))
                        }
                    }
                }
            }
        }

        // Keep up to 220 drivable ways prioritizing major highways so QL.1/XLHN never truncate mid-screen!
        let prioritizedWays = roadGeoms.sorted { a, b in
            if a.0.isMajor != b.0.isMajor { return a.0.isMajor && !b.0.isMajor }
            let pa = highwayPriority(a.0.highwayType)
            let pb = highwayPriority(b.0.highwayType)
            if pa != pb { return pa > pb }
            return a.1 < b.1
        }.prefix(220).map { $0.0 }
        let orderedGeoms = prioritizedWays.sorted { a, b in
            if a.isTunnel != b.isTunnel { return a.isTunnel && !b.isTunnel }
            if a.layer != b.layer { return a.layer < b.layer }
            if a.isBridge != b.isBridge { return !a.isBridge && b.isBridge }
            let pa = highwayPriority(a.highwayType)
            let pb = highwayPriority(b.highwayType)
            if pa != pb { return pa < pb }
            return a.id < b.id
        }
        let orderedFeatures = superMapFeaturesById.values.sorted { $0.1 < $1.1 }.prefix(80).map { $0.0 }
        persistSuperMapTile(for: centerCoord, roads: orderedGeoms, features: orderedFeatures)

        // Compile & cache Slippy Z15 precomputed HD tiles off-main-thread (`Task.detached`), then publish to UI
        LaneTileCacheManager.shared.buildAndCacheTilesAsync(
            roads: orderedGeoms,
            features: orderedFeatures,
            center: centerCoord
        ) { builtTiles in
            TelemetryStore.shared.update { snap in
                snap.osmDataReady = true
                snap.hdTiles = builtTiles
                snap.hdTileRevision += 1
            }
        }

        TelemetryStore.shared.update { snap in
            snap.osmDataReady = true
            snap.osmRoadGeometries = orderedGeoms
            snap.osmSuperMapFeatures = orderedFeatures
            if updateGpsMetadata {
                self.mergeAndPersistCameras(cameras)
                let nearestSignals = signals.sorted { $0.1 < $1.1 }.prefix(8).map { $0.0 }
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
