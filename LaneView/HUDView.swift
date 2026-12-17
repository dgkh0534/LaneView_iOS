import SwiftUI
import UIKit

struct DriverHUD: View {
    let speed: Int?
    let speedTimestamp: Date?
    let distance: Int?
    let caution: Bool
    let gpsStatus: String
    let enabled: Bool
    let liveActivityActive: Bool
    let liveActivityDenied: Bool
    let locationNeedsSettings: Bool
    let thermalThrottled: Bool
    let cameraActive: Bool
    let toggle: () -> Void

    private let accent = Color(red: 0.65, green: 0.92, blue: 0.82)

    private var gpsSubtitle: String {
        guard speed != nil, let ts = speedTimestamp else { return gpsStatus }
        let timeText = ts.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        return "Tốc độ GPS · \(timeText)"
    }

    private func openWaze() {
        let app = UIApplication.shared
        let primary = WazeLinks.preferredLaunchURL(canOpenApp: app.canOpenURL(WazeLinks.appScheme))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Label("HUD", systemImage: "speedometer").font(.headline)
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
            VStack(spacing: 5) {
                Text(speed.map { String($0) } ?? "—")
                    .font(.system(size: 104, weight: .medium)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle(.primary)
                    .accessibilityLabel(speed.map { "\($0) kilomet mỗi giờ" } ?? "Chưa có tốc độ")
                Text("km/h").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                Text(gpsSubtitle).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
            Divider()
            HStack(alignment: .center) {
                Image(systemName: "car.rear.fill").font(.title2).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Xe phía trước").font(.subheadline.weight(.medium))
                    Text(distance != nil ? "Khoảng cách ước tính" : cameraActive ? "Chưa đo" : "Camera chưa bật")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(distance.map { "\($0) m" } ?? "—").font(.title2.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(caution && distance != nil ? Color.orange : Color.primary)
            }
            if caution && distance != nil {
                Text("Nên tăng khoảng cách").font(.caption.weight(.medium)).foregroundStyle(.orange)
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
            Button(action: toggle) {
                Label(enabled ? "Tắt HUD" : "Bật HUD", systemImage: enabled ? "stop.circle" : "play.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 9)
            }.buttonStyle(.glassProminent).tint(.white).foregroundStyle(.black)
            Button(action: openWaze) {
                Label("Mở Waze", systemImage: "location.fill")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 7)
            }.buttonStyle(.glass).foregroundStyle(.white)
            if !enabled {
                Text("Bật HUD để theo dõi tốc độ GPS trong Live Activity khi mở Waze.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18).frame(maxWidth: 480)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 30))
            .overlay { RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            .frame(maxWidth: .infinity)
    }
}
