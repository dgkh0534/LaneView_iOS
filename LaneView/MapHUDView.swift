import SwiftUI
import MapKit
import CoreLocation
import UIKit

/// Native Apple Maps (MapKit) view on iPhone with live GPS speed readout,
/// parked destination search, driving route preview, and direct handoff to Waze.
/// Mounted lazily only when the user opens the Map tab so HUD-only stays cool.
struct MapHUDView: View {
    let speed: Int?
    let speedTimestamp: Date?
    let gpsStatus: String
    let enabled: Bool
    let liveActivityActive: Bool
    let liveActivityDenied: Bool
    let locationNeedsSettings: Bool
    let thermalThrottled: Bool
    let mapHeight: CGFloat
    let toggleHUD: () -> Void

    private let accent = Color(red: 0.65, green: 0.92, blue: 0.82)
    private let hairline = Color.white.opacity(0.11)
    private let mapSurface = Color(red: 0.04, green: 0.045, blue: 0.055)

    @State private var cameraPosition: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @State private var showTraffic = true
    @State private var satellite = false
    @State private var searchText = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var selectedItem: MKMapItem?
    @State private var route: MKRoute?
    @State private var routeError: String?
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var routeTask: Task<Void, Never>?

    private var gpsSubtitle: String {
        guard speed != nil, let ts = speedTimestamp else { return gpsStatus }
        let timeText = ts.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        return "GPS · \(timeText)"
    }

    private func openWaze() {
        let app = UIApplication.shared
        let canOpen = app.canOpenURL(WazeLinks.appScheme)
        let primary: URL
        if let item = selectedItem {
            let coord = item.location.coordinate
            primary = WazeLinks.navigationURL(latitude: coord.latitude, longitude: coord.longitude, canOpenApp: canOpen)
        } else {
            primary = WazeLinks.preferredLaunchURL(canOpenApp: canOpen)
        }
        app.open(primary, options: [:]) { success in
            if !success, let fallback = WazeLinks.fallbackURL(after: primary) {
                DispatchQueue.main.async {
                    app.open(fallback, options: [:], completionHandler: nil)
                }
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func runSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            routeError = nil
            return
        }
        searchTask?.cancel()
        searching = true
        routeError = nil
        searchTask = Task {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
            do {
                let response = try await MKLocalSearch(request: request).start()
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    searching = false
                    searchResults = Array(response.mapItems.prefix(4))
                    if searchResults.isEmpty {
                        routeError = "Không tìm thấy địa điểm phù hợp."
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    searching = false
                    searchResults = []
                    routeError = "Không tìm được địa điểm. Kiểm tra kết nối mạng."
                }
            }
        }
    }

    private func selectDestination(_ item: MKMapItem) {
        selectedItem = item
        searchResults = []
        searchText = item.name ?? searchText
        route = nil
        routeError = nil
        routeTask?.cancel()
        cameraPosition = .item(item)
        routeTask = Task {
            let request = MKDirections.Request()
            request.source = MKMapItem.forCurrentLocation()
            request.destination = item
            request.transportType = .automobile
            do {
                let response = try await MKDirections(request: request).calculate()
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if let first = response.routes.first {
                        route = first
                        let rect = first.polyline.boundingMapRect
                        let padX = max(rect.size.width * 0.25, 400)
                        let padY = max(rect.size.height * 0.25, 400)
                        cameraPosition = .rect(rect.insetBy(dx: -padX, dy: -padY))
                    } else {
                        routeError = "Không tìm thấy lộ trình ô tô."
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    routeError = "Chưa tính được lộ trình từ vị trí hiện tại."
                }
            }
        }
    }

    private func clearRoute() {
        searchTask?.cancel()
        routeTask?.cancel()
        selectedItem = nil
        route = nil
        searchResults = []
        searchText = ""
        routeError = nil
        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    }

    private func formatDistance(_ meters: CLLocationDistance) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000.0)
        }
        return "\(Int(meters.rounded())) m"
    }

    private func formatETA(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((seconds / 60.0).rounded()))
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            return m == 0 ? "\(h) giờ" : "\(h) giờ \(m) phút"
        }
        return "\(mins) phút"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Minimal hairline-underlined search bar + dot-only HUD status (no boxed card)
            HStack(spacing: 10) {
                TextField("Tìm điểm đến (khi xe đỗ)…", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                if searching {
                    ProgressView().controlSize(.small).tint(.white)
                } else if !searchText.isEmpty {
                    Button(action: clearRoute) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xóa tìm kiếm")
                }
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !searching {
                    Button("Tìm", action: runSearch)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                }
                if thermalThrottled {
                    Text("GIẢM TẢI")
                        .font(.caption2.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(.orange)
                }
                Circle()
                    .fill(enabled ? accent : Color.white.opacity(0.20))
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(enabled ? (liveActivityActive ? "HUD đang bật" : "HUD trong ứng dụng") : "HUD đang tắt")
            }
            .padding(.vertical, 10)

            Rectangle().fill(hairline).frame(height: 1)

            if !searchResults.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(searchResults, id: \.self) { item in
                        Button {
                            selectDestination(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Địa điểm")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if let addr = item.address?.shortAddress ?? item.address?.fullAddress, !addr.isEmpty {
                                    Text(addr)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.52))
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(hairline).frame(height: 1)
                    }
                }
            }

            // Crisp full-width map canvas with matte solid overlays (zero frosted glass)
            Map(position: $cameraPosition) {
                UserAnnotation()
                if let item = selectedItem {
                    Marker(item: item)
                }
                if let route = route {
                    MapPolyline(route.polyline).stroke(.blue, lineWidth: 5)
                }
            }
            .mapStyle(
                satellite
                    ? .hybrid(elevation: .flat, pointsOfInterest: .excludingAll, showsTraffic: showTraffic)
                    : .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: showTraffic)
            )
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .frame(height: mapHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(speed.map { String($0) } ?? "—")
                            .font(.system(size: 30, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.white)
                        Text("km/h")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    Text(gpsSubtitle)
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(mapSurface.opacity(0.90), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                }
                .padding(10)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    mapOptionButton("Giao thông", active: showTraffic) { showTraffic.toggle() }
                    mapOptionButton(satellite ? "Bản đồ" : "Vệ tinh", active: satellite) { satellite.toggle() }
                    mapOptionButton("Theo xe", active: false) {
                        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
                    }
                }
                .padding(10)
            }
            .padding(.top, 14)
            .padding(.bottom, 16)

            if let item = selectedItem {
                Rectangle().fill(hairline).frame(height: 1)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name ?? "Điểm đến")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let route = route {
                            Text("\(formatDistance(route.distance)) · \(formatETA(route.expectedTravelTime))")
                                .font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.58))
                        } else if let routeError = routeError {
                            Text(routeError).font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("Đang tính lộ trình…").font(.caption).foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Apple Maps") {
                        item.openInMaps(launchOptions: [
                            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
                        ])
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.22), lineWidth: 1) }
                    .buttonStyle(.plain)

                    Button("Xóa", action: clearRoute)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .buttonStyle(.plain)
                }
                .padding(.vertical, 14)
            } else if let routeError = routeError {
                Text(routeError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.bottom, 12)
            }

            if locationNeedsSettings || (enabled && liveActivityDenied) {
                Rectangle().fill(hairline).frame(height: 1)
                HStack(spacing: 12) {
                    Text(locationNeedsSettings ? gpsStatus : "Live Activities đang tắt — không hiện trên CarPlay/Màn hình khóa")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer(minLength: 4)
                    Button("Cài đặt", action: openSettings)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.24), lineWidth: 1) }
                        .buttonStyle(.plain)
                }
                .padding(.vertical, 12)
            }

            Rectangle().fill(hairline).frame(height: 1)

            // Asymmetric flat OEM action row
            GeometryReader { rowGeo in
                let gap: CGFloat = 10
                let primaryW = max(135, (rowGeo.size.width - gap) * 0.58)
                HStack(spacing: gap) {
                    Button(action: toggleHUD) {
                        Text(enabled ? "Tắt HUD" : "Bật HUD")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: primaryW, height: 46)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)

                    Button(action: openWaze) {
                        Text(selectedItem == nil ? "Mở Waze" : "Đi bằng Waze")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .foregroundStyle(.white)
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 46)
            .padding(.top, 16)

            Text("Apple Maps chạy trên iPhone. Bật HUD rồi mở Waze để chạy song song trên CarPlay.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.42))
                .padding(.top, 12)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
        .onDisappear {
            searchTask?.cancel()
            routeTask?.cancel()
        }
    }

    private func mapOptionButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(active ? Color.black : Color.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(active ? Color.white : mapSurface.opacity(0.90), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.white.opacity(active ? 0.0 : 0.18), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }
}
