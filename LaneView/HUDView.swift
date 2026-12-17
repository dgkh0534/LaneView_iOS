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
    private let hairline = Color.white.opacity(0.11)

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
        VStack(alignment: .leading, spacing: 0) {
            // Top editorial metadata strip (no card box, dot-only status)
            HStack(alignment: .center, spacing: 10) {
                Text(gpsSubtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
                if thermalThrottled {
                    Text("GIẢM TẢI")
                        .font(.caption2.weight(.semibold))
                        .tracking(1.0)
                        .foregroundStyle(.orange)
                }
                Circle()
                    .fill(enabled ? accent : Color.white.opacity(0.20))
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(enabled ? (liveActivityActive ? "HUD đang bật" : "HUD trong ứng dụng") : "HUD đang tắt")
            }
            .padding(.top, 10)
            .padding(.bottom, 18)

            // Hero speed display — generous whitespace & typographic contrast
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                Text(speed.map { String($0) } ?? "—")
                    .font(.system(size: 112, weight: .light, design: .default))
                    .monospacedDigit()
                    .minimumScaleFactor(0.48)
                    .lineLimit(1)
                    .foregroundStyle(speed != nil ? .white : .white.opacity(0.32))
                    .accessibilityLabel(speed.map { "\($0) kilomet mỗi giờ" } ?? "Chưa có tốc độ")
                Text("km/h")
                    .font(.title3.weight(.regular))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.bottom, 12)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 26)

            Rectangle().fill(hairline).frame(height: 1)

            // Asymmetric 2-column lead distance telemetry row
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("XE PHÍA TRƯỚC")
                        .font(.caption2.weight(.semibold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.48))
                    Text(distance != nil ? "Khoảng cách ước tính" : cameraActive ? "Chưa đo" : "Camera chưa bật")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.66))
                }
                Spacer(minLength: 8)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(distance.map { String($0) } ?? "—")
                        .font(.system(size: 34, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(caution && distance != nil ? Color.orange : .white)
                    if distance != nil {
                        Text("m")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
            }
            .padding(.vertical, 20)

            if caution && distance != nil {
                Text("Nên tăng khoảng cách")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.bottom, 14)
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
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                        }
                }
                .padding(.vertical, 14)
            }

            Rectangle().fill(hairline).frame(height: 1)

            // Asymmetric flat OEM action row (solid white primary + hairline secondary, no glassmorphism)
            GeometryReader { rowGeo in
                let gap: CGFloat = 10
                let primaryW = max(140, (rowGeo.size.width - gap) * 0.62)
                HStack(spacing: gap) {
                    Button(action: toggle) {
                        Text(enabled ? "Tắt HUD" : "Bật HUD")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: primaryW, height: 48)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)

                    Button(action: openWaze) {
                        Text("Mở Waze")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .foregroundStyle(.white)
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 48)
            .padding(.top, 22)

            if !enabled {
                Text("Bật HUD để theo dõi tốc độ GPS trên Live Activity khi mở Waze.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.top, 14)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}
