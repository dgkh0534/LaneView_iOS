import Foundation
import CoreLocation

/// High-Precision OpenStreetMap Road Metadata & Lane-Geometry Engine for Vietnam (v1.5.2).
/// - Strict <= 26m GPS accuracy gate & 28m perpendicular segment-distance road snapping
/// - Prevents residential streets from inheriting a parallel highway's speed limit
/// - Vietnam road-class speed limit defaults (50/60/80/100) when OSM `maxspeed` tag is missing
final class OsmRoadDataEngine {

    static let shared = OsmRoadDataEngine()

    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
    ]
    private var endpointIndex = 0
    private let session: URLSession
    private var lastQueryLocation: CLLocation?
    private var lastQueryTime: Date = .distantPast
    private var isFetching = false

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 9
        cfg.timeoutIntervalForResource = 12
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/1.5.3 (iOS)"]
        session = URLSession(configuration: cfg)
    }

    func updateIfNeeded(for location: CLLocation) {
        updateNearbyCameraDistance(from: location)

        // Reject noisy fixes (> 26m) for road snapping so we never snap onto a parallel highway
        if location.horizontalAccuracy < 0 || location.horizontalAccuracy > 26.0 {
            return
        }

        let now = Date()
        if isFetching { return }
        if let prev = lastQueryLocation {
            let moved = location.distance(from: prev)
            let elapsed = now.timeIntervalSince(lastQueryTime)
            if moved < 45 && elapsed < 10 {
                return
            }
        }
        lastQueryLocation = location
        lastQueryTime = now
        fetchOsmData(around: location.coordinate)
    }

    private func updateNearbyCameraDistance(from location: CLLocation) {
        let nodes = TelemetryStore.shared.snapshot.osmNodes
        guard !nodes.isEmpty else { return }
        var nearestCam: Int? = nil
        for node in nodes where node.isSpeedCamera {
            let camLoc = CLLocation(latitude: node.latitude, longitude: node.longitude)
            let d = Int(location.distance(from: camLoc).rounded())
            if d <= 300 {
                if nearestCam == nil || d < (nearestCam ?? Int.max) {
                    nearestCam = d
                }
            }
        }
        if TelemetryStore.shared.snapshot.nearbyCameraMeters != nearestCam {
            TelemetryStore.shared.update { snap in
                snap.nearbyCameraMeters = nearestCam
            }
        }
    }

    private func fetchOsmData(around coord: CLLocationCoordinate2D) {
        isFetching = true
        let lat = String(format: "%.6f", coord.latitude)
        let lon = String(format: "%.6f", coord.longitude)

        let ql = """
        [out:json][timeout:8];
        (
          way(around:32,\(lat),\(lon))["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian"];
          way(around:260,\(lat),\(lon))["highway"~"^(motorway|trunk|primary|secondary|tertiary|motorway_link|trunk_link|primary_link|secondary_link)$"];
          node(around:600,\(lat),\(lon))["highway"="speed_camera"];
          node(around:600,\(lat),\(lon))["enforcement"="maxspeed"];
          node(around:450,\(lat),\(lon))["highway"="traffic_signals"];
        );
        out tags geom;
        """

        let urlStr = endpoints[endpointIndex % endpoints.count]
        guard let url = URL(string: urlStr) else {
            isFetching = false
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
            defer { self.isFetching = false }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                self.endpointIndex += 1
                return
            }
            guard error == nil, let data = data else {
                self.endpointIndex += 1
                return
            }
            self.parseOverpassJson(data, userCoord: coord)
        }.resume()
    }

    private func parseOverpassJson(_ data: Data, userCoord: CLLocationCoordinate2D) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return }

        var bestWayScore = -Double.infinity
        var roadName: String? = nil
        var parsedLanes: Int? = nil
        var parsedMaxSpeed: Int? = nil
        var parsedTurnLanes: [String] = []

        var roadGeoms: [(OsmRoadGeometry, Double)] = []
        var cameras: [OsmCameraNode] = []
        var signals: [(OsmCameraNode, Double)] = []
        let userLoc = CLLocation(latitude: userCoord.latitude, longitude: userCoord.longitude)

        for el in elements {
            guard let type = el["type"] as? String,
                  let tags = el["tags"] as? [String: Any] else { continue }

            if type == "way", let wayId = el["id"] as? Int64 {
                let hw = (tags["highway"] as? String ?? "").lowercased()
                let isOneWay = (tags["oneway"] as? String)?.lowercased() == "yes"
                let isMajor = (hw == "motorway" || hw == "trunk" || hw == "primary" || hw == "secondary" || hw.hasSuffix("_link"))

                let wayLanes: Int
                if let lf = tags["lanes:forward"] as? String, let n = Int(lf), n > 0 {
                    wayLanes = max(2, min(4, n))
                } else if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                    wayLanes = max(2, min(4, (!isOneWay && n >= 4) ? n / 2 : n))
                } else {
                    wayLanes = defaultLanesForHighway(hw)
                }

                var coords: [OsmCoord] = []
                if let geomArr = el["geometry"] as? [[String: Any]] {
                    for pt in geomArr {
                        if let pLat = pt["lat"] as? Double, let pLon = pt["lon"] as? Double {
                            coords.append(OsmCoord(latitude: pLat, longitude: pLon))
                        }
                    }
                }
                guard coords.count >= 2 else { continue }

                // True perpendicular distance from user GPS to closest road segment
                let minDist = minDistanceToPolylineMeters(lat: userCoord.latitude, lon: userCoord.longitude, coords: coords)

                if isMajor || hw == "tertiary" || minDist <= 38.0 {
                    let simplified = simplifyCoords(coords, maxPoints: 36)
                    let totalLanesForOverlay: Int
                    if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                        totalLanesForOverlay = max(2, min(6, n))
                    } else {
                        totalLanesForOverlay = isOneWay ? wayLanes : max(2, wayLanes * 2)
                    }
                    let geom = OsmRoadGeometry(
                        id: wayId,
                        coordinates: simplified,
                        lanes: totalLanesForOverlay,
                        isOneWay: isOneWay,
                        isMajor: isMajor
                    )
                    roadGeoms.append((geom, minDist))
                }

                // Distance-first snapping within 28m so residential streets never pick up a nearby highway
                if minDist <= 28.0 {
                    let prio = Double(highwayPriority(hw))
                    let score = -minDist * 3.0 + prio * 1.4
                    if score > bestWayScore {
                        bestWayScore = score
                        if let name = tags["name"] as? String, !name.isEmpty {
                            roadName = name
                        }
                        parsedLanes = wayLanes

                        let explicitMs = parseMaxSpeedTag(tags)
                        parsedMaxSpeed = explicitMs ?? vietnamDefaultSpeedLimit(hw: hw, isOneWay: isOneWay, lanes: wayLanes)

                        let tlRaw = (tags["turn:lanes:forward"] as? String) ?? (tags["turn:lanes"] as? String)
                        if let tl = tlRaw, !tl.isEmpty {
                            parsedTurnLanes = tl.split(separator: "|", omittingEmptySubsequences: false).map { String($0) }
                        }
                    }
                }
            } else if type == "node",
                      let id = el["id"] as? Int64,
                      let lat = el["lat"] as? Double,
                      let lon = el["lon"] as? Double {
                let hw = (tags["highway"] as? String ?? "").lowercased()
                let enf = (tags["enforcement"] as? String ?? "").lowercased()
                let msStr = tags["maxspeed"] as? String
                let ms = msStr.flatMap { Int($0.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()) }

                if hw == "speed_camera" || enf == "maxspeed" {
                    cameras.append(OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: true, maxspeed: ms))
                } else if hw == "traffic_signals" {
                    let d = userLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
                    let node = OsmCameraNode(id: id, latitude: lat, longitude: lon, isSpeedCamera: false, maxspeed: nil)
                    signals.append((node, d))
                }
            }
        }

        let topGeoms = roadGeoms.sorted { $0.1 < $1.1 }.prefix(30).map { $0.0 }
        let nearestSignals = signals.sorted { $0.1 < $1.1 }.prefix(8).map { $0.0 }
        let combinedNodes = cameras + nearestSignals

        TelemetryStore.shared.update { snap in
            snap.osmDataReady = true
            snap.osmNodes = combinedNodes
            snap.osmRoadGeometries = Array(topGeoms)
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
                snap.speedLimitKmh = ms
                snap.speedLimitSource = "OSM"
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
        case "service": return 1
        default: return 2
        }
    }

    private func defaultLanesForHighway(_ hw: String) -> Int {
        switch hw {
        case "motorway", "trunk": return 4
        case "primary", "secondary": return 3
        default: return 2
        }
    }
}
