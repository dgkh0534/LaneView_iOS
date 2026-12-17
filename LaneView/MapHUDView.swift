import SwiftUI
import MapKit
import UIKit

/// Native Apple Maps (MapKit) view on iPhone with live GPS speed badge,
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("Apple Maps", systemImage: "map").font(.headline)
                Spacer()
                if thermalThrottled {
                    Label("Giảm tải", systemImage: "thermometer.medium")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                }
                Circle()
                    .fill(enabled ? accent : Color.secondary.opacity(0.35))
                    .frame(width: 9, height: 9)
                    .accessibilityLabel(enabled ? (liveActivityActive ? "HUD đang bật" : "HUD trong ứng dụng") : "HUD đang tắt")
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(.secondary)
                TextField("Tìm điểm đến (chỉ thao tác khi xe đỗ)…", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                if searching {
                    ProgressView().controlSize(.small).tint(.white)
                } else if !searchText.isEmpty {
                    Button {
                        clearRoute()
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.accessibilityLabel("Xóa tìm kiếm")
                }
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !searching {
                    Button("Tìm", action: runSearch)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.glass)
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))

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
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        if item != searchResults.last {
                            Divider().opacity(0.35)
                        }
                    }
                }
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
            }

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
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(speed.map { String($0) } ?? "—")
                            .font(.system(size: 32, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.white)
                        Text("km/h").font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.72))
                    }
                    Text(gpsSubtitle)
                        .font(.caption2).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(10)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 6) {
                    Button {
                        showTraffic.toggle()
                    } label: {
                        Label("Giao thông", systemImage: showTraffic ? "car.2.fill" : "car.2")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(showTraffic ? .white : .secondary)

                    Button {
                        satellite.toggle()
                    } label: {
                        Label(satellite ? "Bản đồ" : "Vệ tinh", systemImage: satellite ? "map" : "globe.asia.australia")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(.white)

                    Button {
                        cameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
                    } label: {
                        Label("Theo xe", systemImage: "location.north.line.fill")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .foregroundStyle(.white)
                }
                .padding(10)
            }

            if let item = selectedItem {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name ?? "Điểm đến")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let route = route {
                            Text("\(formatDistance(route.distance)) · \(formatETA(route.expectedTravelTime))")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        } else if let routeError = routeError {
                            Text(routeError).font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("Đang tính lộ trình…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Apple Maps") {
                        item.openInMaps(launchOptions: [
                            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
                        ])
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.glass)
                    .foregroundStyle(.white)

                    Button("Xóa", action: clearRoute)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.glass)
                        .foregroundStyle(.white)
                }
                .padding(10)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
            } else if let routeError = routeError {
                Text(routeError).font(.caption).foregroundStyle(.orange)
            }

            if locationNeedsSettings || (enabled && liveActivityDenied) {
                HStack(spacing: 10) {
                    Text(locationNeedsSettings ? gpsStatus : "Live Activities đang tắt — không hiện trên CarPlay/Màn hình khóa")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer(minLength: 4)
                    Button("Cài đặt", action: openSettings)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.glass)
                        .foregroundStyle(.white)
                }
            }

            HStack(spacing: 10) {
                Button(action: toggleHUD) {
                    Label(enabled ? "Tắt HUD" : "Bật HUD", systemImage: enabled ? "stop.circle" : "play.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)

                Button(action: openWaze) {
                    Label(selectedItem == nil ? "Mở Waze" : "Đi bằng Waze", systemImage: "location.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.glass)
                .foregroundStyle(.white)
            }

            Text("Apple Maps chạy độc lập trên iPhone (không gồm cảnh báo camera của Waze). Bật HUD rồi mở Waze để chạy song song trên CarPlay.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: 520)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 30))
        .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
        .frame(maxWidth: .infinity)
        .onDisappear {
            searchTask?.cancel()
            routeTask?.cancel()
        }
    }
}
