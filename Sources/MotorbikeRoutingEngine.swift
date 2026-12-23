import Foundation
import MapKit
import CoreLocation

/// Navigation vehicle mode: Car (Ô tô) vs. Motorbike (Xe máy)
enum NavigationVehicleMode: String, Codable {
    case car = "car"
    case motorbike = "motorbike"

    var displayName: String {
        switch self {
        case .car: return "Ô tô"
        case .motorbike: return "Xe máy"
        }
    }
}

/// Unified maneuver step used by both Apple MapKit (Car) and Valhalla OSM (Motorbike)
struct NavRouteStep {
    let instructions: String
    let distanceM: Double
    let maneuverCoordinate: CLLocationCoordinate2D
}

/// Unified route object rendered & guided identically inside LaneView Pro
struct UnifiedNavRoute {
    let mode: NavigationVehicleMode
    let polyline: MKPolyline
    let distanceM: Double
    let expectedTravelTimeSec: Double
    let steps: [NavRouteStep]
    let sourceLabel: String
}

/// Dual-Mode Routing Engine for Vietnam:
/// - Car (.car): Apple MKDirections (.automobile) — stays on car-legal roads & expressways, avoids narrow alleys.
/// - Motorbike (.motorbike): Valhalla OpenStreetMap (`costing: motorcycle`) avoiding motorways & `motorcycle=no`
///   roads/overpasses, with automatic Apple MKDirections (`highwayPreference = .avoid`) fallback.
final class MotorbikeRoutingEngine {

    static let shared = MotorbikeRoutingEngine()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.5
        cfg.timeoutIntervalForResource = 6.0
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/2.6.1 (iOS)"]
        session = URLSession(configuration: cfg)
    }

    func calculateRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: NavigationVehicleMode,
        avoidTolls: Bool = false,
        avoidHighways: Bool = false,
        completion: @escaping (UnifiedNavRoute?) -> Void
    ) {
        calculateRoutes(from: origin, to: destination, mode: mode, avoidTolls: avoidTolls, avoidHighways: avoidHighways) { routes in
            completion(routes.first)
        }
    }

    func calculateRoutes(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: NavigationVehicleMode,
        avoidTolls: Bool = false,
        avoidHighways: Bool = false,
        completion: @escaping ([UnifiedNavRoute]) -> Void
    ) {
        switch mode {
        case .car:
            calculateAppleRoutes(from: origin, to: destination, mode: .car, avoidTolls: avoidTolls, avoidHighways: avoidHighways, sourceLabel: "Ô tô", completion: completion)
        case .motorbike:
            // Query Valhalla OSM (respects motorcycle=no & avoids expressways) + Apple fallback in parallel
            let group = DispatchGroup()
            let lock = NSLock()
            var valhallaRoute: UnifiedNavRoute? = nil
            var appleRoutes: [UnifiedNavRoute] = []

            group.enter()
            calculateValhallaMotorbikeRoute(from: origin, to: destination) { route in
                lock.lock()
                valhallaRoute = route
                lock.unlock()
                group.leave()
            }

            group.enter()
            calculateAppleRoutes(from: origin, to: destination, mode: .motorbike, avoidTolls: true, avoidHighways: true, sourceLabel: "Xe máy") { routes in
                lock.lock()
                appleRoutes = routes
                lock.unlock()
                group.leave()
            }

            group.notify(queue: .main) {
                var merged: [UnifiedNavRoute] = []
                if let vr = valhallaRoute {
                    merged.append(vr)
                }
                for ar in appleRoutes where merged.count < 3 {
                    // Avoid duplicate route with nearly identical distance & time
                    let isDup = merged.contains {
                        abs($0.distanceM - ar.distanceM) < 120 && abs($0.expectedTravelTimeSec - ar.expectedTravelTimeSec) < 45
                    }
                    if !isDup {
                        merged.append(ar)
                    }
                }
                completion(merged)
            }
        }
    }

    // MARK: - Apple MapKit Directions (Up to 3 Alternate Routes, 100% Pixel-Snapped to Apple Maps)
    private func calculateAppleRoutes(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: NavigationVehicleMode,
        avoidTolls: Bool,
        avoidHighways: Bool,
        sourceLabel: String,
        completion: @escaping ([UnifiedNavRoute]) -> Void
    ) {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        req.transportType = .automobile
        req.requestsAlternateRoutes = true
        req.highwayPreference = avoidHighways ? .avoid : .any
        req.tollPreference = avoidTolls ? .avoid : .any

        MKDirections(request: req).calculate { resp, _ in
            guard let mkRoutes = resp?.routes, !mkRoutes.isEmpty else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let sorted = mkRoutes.sorted { $0.expectedTravelTime < $1.expectedTravelTime }.prefix(3)
            let unifiedList: [UnifiedNavRoute] = sorted.map { mkRoute in
                let steps: [NavRouteStep] = mkRoute.steps.compactMap { s in
                    let text = s.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return NavRouteStep(
                        instructions: text,
                        distanceM: s.distance,
                        maneuverCoordinate: s.polyline.coordinate
                    )
                }
                return UnifiedNavRoute(
                    mode: mode,
                    polyline: mkRoute.polyline,
                    distanceM: mkRoute.distance,
                    expectedTravelTimeSec: mkRoute.expectedTravelTime,
                    steps: steps,
                    sourceLabel: sourceLabel
                )
            }
            DispatchQueue.main.async { completion(unifiedList) }
        }
    }

    // MARK: - Valhalla OpenStreetMap Motorcycle Routing (Respects motorcycle=no & avoids motorways)
    private func calculateValhallaMotorbikeRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        completion: @escaping (UnifiedNavRoute?) -> Void
    ) {
        guard let url = URL(string: "https://valhalla1.openstreetmap.de/route") else {
            completion(nil)
            return
        }

        let body: [String: Any] = [
            "locations": [
                ["lat": origin.latitude, "lon": origin.longitude],
                ["lat": destination.latitude, "lon": destination.longitude]
            ],
            "costing": "motorcycle",
            "costing_options": [
                "motorcycle": [
                    "use_highways": 0.05,
                    "use_tolls": 0.0,
                    "use_trails": 0.0
                ]
            ],
            "directions_options": [
                "units": "kilometers",
                "language": "vi-VN"
            ]
        ]

        guard let jsonData = try? JSONSerialization.data(withJSONObject: body, options: []) else {
            completion(nil)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = jsonData

        session.dataTask(with: req) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let trip = root["trip"] as? [String: Any],
                  let legs = trip["legs"] as? [[String: Any]],
                  let firstLeg = legs.first,
                  let shapeStr = firstLeg["shape"] as? String else {
                completion(nil)
                return
            }

            var coords = Self.decodePolyline6(shapeStr)
            guard coords.count >= 2 else {
                completion(nil)
                return
            }

            let summary = trip["summary"] as? [String: Any]
            let distKm = (summary?["length"] as? Double) ?? 0
            let timeSec = (summary?["time"] as? Double) ?? 60

            var steps: [NavRouteStep] = []
            if let maneuvers = firstLeg["maneuvers"] as? [[String: Any]] {
                for m in maneuvers {
                    let instr = (m["instruction"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !instr.isEmpty else { continue }
                    let lenKm = (m["length"] as? Double) ?? 0
                    let shapeIdx = (m["begin_shape_index"] as? Int) ?? 0
                    let safeIdx = max(0, min(coords.count - 1, shapeIdx))
                    steps.append(NavRouteStep(
                        instructions: instr,
                        distanceM: lenKm * 1000.0,
                        maneuverCoordinate: coords[safeIdx]
                    ))
                }
            }

            let polyline = MKPolyline(coordinates: &coords, count: coords.count)
            let unified = UnifiedNavRoute(
                mode: .motorbike,
                polyline: polyline,
                distanceM: distKm * 1000.0,
                expectedTravelTimeSec: timeSec,
                steps: steps,
                sourceLabel: "Xe máy • Tránh cao tốc"
            )
            completion(unified)
        }.resume()
    }

    /// Decodes Valhalla Encoded Polyline6 (precision 1e6)
    private static func decodePolyline6(_ encoded: String) -> [CLLocationCoordinate2D] {
        var coords: [CLLocationCoordinate2D] = []
        let bytes = Array(encoded.utf8)
        var index = 0
        var lat = 0
        var lon = 0

        while index < bytes.count {
            var b = 0
            var shift = 0
            var result = 0
            repeat {
                guard index < bytes.count else { break }
                b = Int(bytes[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            let dLat = (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            lat += dLat

            shift = 0
            result = 0
            repeat {
                guard index < bytes.count else { break }
                b = Int(bytes[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
            } while b >= 0x20
            let dLon = (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            lon += dLon

            coords.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e6, longitude: Double(lon) / 1e6))
        }
        return coords
    }
}
