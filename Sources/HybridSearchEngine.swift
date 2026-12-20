import Foundation
import CoreLocation
import MapKit

struct HybridSearchResult {
    let title: String
    let subtitle: String
    let distanceText: String?
    let coordinate: CLLocationCoordinate2D?
    let appleCompletion: MKLocalSearchCompletion?
    let isOsmSource: Bool
}

/// Hybrid Vietnam Place Search Engine (0đ, No API Key):
/// Combines Photon (OpenStreetMap Vietnam — rich alleys, house numbers, local shops, landmarks)
/// with Apple MapKit Local Search Completer, deduplicated and distance-annotated.
final class HybridSearchEngine {

    private let session: URLSession
    private var activeTask: URLSessionDataTask?
    private var debounceWork: DispatchWorkItem?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 8
        cfg.httpAdditionalHeaders = ["User-Agent": "LaneViewPro/1.5.0 (iOS)"]
        session = URLSession(configuration: cfg)
    }

    func cancel() {
        debounceWork?.cancel()
        activeTask?.cancel()
    }

    func searchPhoton(
        query: String,
        near coord: CLLocationCoordinate2D?,
        completion: @escaping ([HybridSearchResult]) -> Void
    ) {
        debounceWork?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            completion([])
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.performPhotonRequest(query: trimmed, near: coord, completion: completion)
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func performPhotonRequest(
        query: String,
        near coord: CLLocationCoordinate2D?,
        completion: @escaping ([HybridSearchResult]) -> Void
    ) {
        activeTask?.cancel()

        var comps = URLComponents(string: "https://photon.komoot.io/api/")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "10"),
            // Vietnam bounding box (minLon, minLat, maxLon, maxLat)
            URLQueryItem(name: "bbox", value: "102.1,8.1,109.5,23.5")
        ]
        if let c = coord {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.5f", c.latitude)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.5f", c.longitude)))
        }
        comps?.queryItems = items

        guard let url = comps?.url else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        let task = session.dataTask(with: url) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data else {
                DispatchQueue.main.async { completion([]) }
                return
            }

            let parsed = Self.parsePhotonGeoJson(data, userCoord: coord)
            DispatchQueue.main.async {
                completion(parsed)
            }
        }
        activeTask = task
        task.resume()
    }

    private static func parsePhotonGeoJson(_ data: Data, userCoord: CLLocationCoordinate2D?) -> [HybridSearchResult] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else { return [] }

        let userLoc = userCoord.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        var results: [HybridSearchResult] = []
        var seenKeys = Set<String>()

        for feat in features {
            guard let geom = feat["geometry"] as? [String: Any],
                  let coords = geom["coordinates"] as? [Double], coords.count >= 2,
                  let props = feat["properties"] as? [String: Any] else { continue }

            let lon = coords[0]
            let lat = coords[1]
            let name = (props["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let house = (props["housenumber"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let street = (props["street"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let district = (props["district"] as? String) ?? (props["locality"] as? String) ?? ""
            let city = (props["city"] as? String) ?? (props["county"] as? String) ?? (props["state"] as? String) ?? ""

            let title: String
            if !name.isEmpty {
                title = name
            } else if !house.isEmpty && !street.isEmpty {
                title = "\(house) \(street)"
            } else if !street.isEmpty {
                title = street
            } else {
                continue
            }

            var addrParts: [String] = []
            if !house.isEmpty && !street.isEmpty && title != "\(house) \(street)" {
                addrParts.append("\(house) \(street)")
            } else if !street.isEmpty && title != street {
                addrParts.append(street)
            }
            if !district.isEmpty && district != title {
                addrParts.append(district)
            }
            if !city.isEmpty && city != district && city != title {
                addrParts.append(city)
            }

            let subtitle = addrParts.isEmpty ? "Việt Nam (OSM)" : addrParts.joined(separator: ", ")
            let dedupeKey = "\(title.lowercased())|\(subtitle.lowercased())"
            if seenKeys.contains(dedupeKey) { continue }
            seenKeys.insert(dedupeKey)

            var distText: String? = nil
            if let uLoc = userLoc {
                let d = uLoc.distance(from: CLLocation(latitude: lat, longitude: lon))
                if d < 1000 {
                    distText = "\(Int(d.rounded())) m"
                } else {
                    distText = String(format: "%.1f km", d / 1000.0)
                }
            }

            results.append(HybridSearchResult(
                title: title,
                subtitle: subtitle,
                distanceText: distText,
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                appleCompletion: nil,
                isOsmSource: true
            ))
        }

        return results
    }
}
