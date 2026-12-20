import Foundation
import CoreLocation

/// Live OpenStreetMap (Overpass API) Road Metadata & Lane-Geometry Engine for Vietnam.
/// Fetches real road `lanes`, `maxspeed`, `turn:lanes`, road centerline geometries (for solid/dashed
/// lane-marking overlays), `highway=speed_camera`, and `highway=traffic_signals` around live GPS.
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
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/1.5.0 (iOS)"]
        session = URLSession(configuration: cfg)
    }

    func updateIfNeeded(for location: CLLocation) {
        updateNearbyCameraDistance(from: location)

        let now = Date()
        if isFetching { return }
        if let prev = lastQueryLocation {
            let moved = location.distance(from: prev)
            let elapsed = now.timeIntervalSince(lastQueryTime)
            if moved < 120 && elapsed < 20 {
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

        // Overpass QL: current road ways (45m) + major roads for lane markings (240m) + cameras & lights
        let ql = """
        [out:json][timeout:8];
        (
          way(around:45,\(lat),\(lon))["highway"]["highway"!~"footway|path|steps|cycleway|pedestrian|service"];
          way(around:240,\(lat),\(lon))["highway"~"^(motorway|trunk|primary|secondary|tertiary)$"];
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
                let isMajor = (hw == "motorway" || hw == "trunk" || hw == "primary" || hw == "secondary")

                // Parse lane count
                let wayLanes: Int
                if let lf = tags["lanes:forward"] as? String, let n = Int(lf), n > 0 {
                    wayLanes = max(2, min(4, n))
                } else if let lStr = tags["lanes"] as? String, let n = Int(lStr), n > 0 {
                    wayLanes = max(2, min(4, (!isOneWay && n >= 4) ? n / 2 : n))
                } else {
                    wayLanes = defaultLanesForHighway(hw)
                }

                // Extract geometry and compute minimum distance to user
                var coords: [OsmCoord] = []
                var minDist = Double.greatestFiniteMagnitude
                if let geomArr = el["geometry"] as? [[String: Any]] {
                    for pt in geomArr {
                        if let pLat = pt["lat"] as? Double, let pLon = pt["lon"] as? Double {
                            coords.append(OsmCoord(latitude: pLat, longitude: pLon))
                            let d = userLoc.distance(from: CLLocation(latitude: pLat, longitude: pLon))
                            if d < minDist { minDist = d }
                        }
                    }
                }

                // Add road geometry for lane-marking overlay (major roads or current road within 50m)
                if coords.count >= 2 && (isMajor || hw == "tertiary" || minDist <= 50.0) {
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

                // Only use ways within 48m of the user for current-road metadata
                if minDist <= 48.0 {
                    let prio = Double(highwayPriority(hw))
                    let score = prio * 10.0 - minDist * 0.5
                    if score > bestWayScore {
                        bestWayScore = score
                        if let name = tags["name"] as? String, !name.isEmpty {
                            roadName = name
                        }
                        parsedLanes = wayLanes

                        if let msStr = tags["maxspeed"] as? String {
                            let digits = msStr.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
                            if let spd = Int(digits), spd >= 20 && spd <= 130 {
                                parsedMaxSpeed = spd
                            }
                        }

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

        // Keep nearest 22 road geometries + all speed cameras + nearest 8 traffic signals
        let topGeoms = roadGeoms.sorted { $0.1 < $1.1 }.prefix(22).map { $0.0 }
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
