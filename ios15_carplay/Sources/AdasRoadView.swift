import UIKit

/// Minimal Apple CarPlay Speed + Minimum Safe Distance Widget (iOS 15+, zero logo).
/// Displays ONLY current GPS speed (km/h) and Vietnam-standard minimum safe following distance (m).
/// Ultra-lightweight & thermal-safe for iPhone 7.
final class AdasRoadView: UIView {

    private var observer: NSObjectProtocol?
    private let bgColor = UIColor(red: 9/255, green: 12/255, blue: 18/255, alpha: 1)

    var isCompactDashboard: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isOpaque = true
        backgroundColor = bgColor
        contentMode = .redraw

        observer = NotificationCenter.default.addObserver(
            forName: TelemetryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.setNeedsDisplay()
        }
    }

    deinit {
        if let obs = observer {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 10, rect.height > 10 else { return }

        let snap = TelemetryStore.shared.snapshot
        let activeSpeedKmh: Int? = snap.demoMode ? 64 : snap.speedKmh
        let minSafeM = TelemetryStore.minSafeDistanceM(for: activeSpeedKmh)

        // Clean deep dark background
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(rect)

        let safe = rect.inset(by: safeAreaInsets)
        let pad = min(max(min(safe.width, safe.height) * 0.06, 10), 22)
        let cardRect = safe.insetBy(dx: pad, dy: pad)
        guard cardRect.width > 20, cardRect.height > 20 else { return }

        // Borderless dark glass widget container (zero logo)
        let cornerRadius = min(22, min(cardRect.width, cardRect.height) * 0.16)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: cornerRadius)
        ctx.saveGState()
        ctx.setFillColor(UIColor(red: 16/255, green: 21/255, blue: 31/255, alpha: 1).cgColor)
        ctx.addPath(cardPath.cgPath)
        ctx.fillPath()
        ctx.restore()

        let isWide = cardRect.width >= cardRect.height * 1.35
        let speedStr = activeSpeedKmh.map { "\($0)" } ?? "—"
        let speedMuted = (activeSpeedKmh == nil || activeSpeedKmh == 0)
        let distValueStr = minSafeM.map { "\($0) m" } ?? "—"
        let distSubLabel = "Khoảng cách tối thiểu"

        let speedColor = speedMuted ? UIColor.white.withAlphaComponent(0.45) : UIColor.white
        let unitColor = UIColor.white.withAlphaComponent(0.60)
        let distColor = (minSafeM != nil)
            ? UIColor(red: 64/255, green: 224/255, blue: 136/255, alpha: 1)
            : UIColor.white.withAlphaComponent(0.45)
        let labelColor = UIColor.white.withAlphaComponent(0.65)

        if isWide {
            // Side-by-side layout for wide CarPlay / Dashboard screens
            let leftRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardRect.width * 0.5, height: cardRect.height)
            let rightRect = CGRect(x: cardRect.midX, y: cardRect.minY, width: cardRect.width * 0.5, height: cardRect.height)

            // Subtle vertical divider
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(
                x: cardRect.midX - 0.5,
                y: cardRect.minY + cardRect.height * 0.18,
                width: 1,
                height: cardRect.height * 0.64
            ))

            drawSpeedBlock(in: leftRect, speedStr: speedStr, speedColor: speedColor, unitColor: unitColor)
            drawMinDistanceBlock(in: rightRect, title: distSubLabel, valueStr: distValueStr, labelColor: labelColor, valueColor: distColor)
        } else {
            // Stacked layout for compact square/vertical CarPlay Dashboard widget
            let topRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardRect.width, height: cardRect.height * 0.54)
            let botRect = CGRect(x: cardRect.minX, y: cardRect.minY + cardRect.height * 0.54, width: cardRect.width, height: cardRect.height * 0.46)

            // Subtle horizontal divider
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(
                x: cardRect.minX + cardRect.width * 0.14,
                y: topRect.maxY - 0.5,
                width: cardRect.width * 0.72,
                height: 1
            ))

            drawSpeedBlock(in: topRect, speedStr: speedStr, speedColor: speedColor, unitColor: unitColor)
            drawMinDistanceBlock(in: botRect, title: distSubLabel, valueStr: distValueStr, labelColor: labelColor, valueColor: distColor)
        }
    }

    private func drawSpeedBlock(in area: CGRect, speedStr: String, speedColor: UIColor, unitColor: UIColor) {
        let baseH = min(area.height, area.width * 0.9)
        let speedFont = UIFont.monospacedDigitSystemFont(ofSize: max(28, min(92, baseH * 0.54)), weight: .bold)
        let unitFont = UIFont.systemFont(ofSize: max(12, min(22, baseH * 0.15)), weight: .medium)

        let speedAttr: [NSAttributedString.Key: Any] = [.font: speedFont, .foregroundColor: speedColor]
        let unitAttr: [NSAttributedString.Key: Any] = [.font: unitFont, .foregroundColor: unitColor]

        let speedSize = (speedStr as NSString).size(withAttributes: speedAttr)
        let unitSize = ("km/h" as NSString).size(withAttributes: unitAttr)
        let gap: CGFloat = max(2, baseH * 0.02)
        let totalH = speedSize.height + gap + unitSize.height
        let startY = area.midY - totalH * 0.5

        let speedRect = CGRect(x: area.midX - speedSize.width * 0.5, y: startY, width: speedSize.width, height: speedSize.height)
        (speedStr as NSString).draw(in: speedRect, withAttributes: speedAttr)

        let unitRect = CGRect(x: area.midX - unitSize.width * 0.5, y: speedRect.maxY + gap, width: unitSize.width, height: unitSize.height)
        ("km/h" as NSString).draw(in: unitRect, withAttributes: unitAttr)
    }

    private func drawMinDistanceBlock(in area: CGRect, title: String, valueStr: String, labelColor: UIColor, valueColor: UIColor) {
        let baseH = min(area.height, area.width * 0.85)
        let labelFont = UIFont.systemFont(ofSize: max(11, min(18, baseH * 0.145)), weight: .medium)
        let valueFont = UIFont.monospacedDigitSystemFont(ofSize: max(24, min(68, baseH * 0.42)), weight: .bold)

        let labelAttr: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: labelColor]
        let valueAttr: [NSAttributedString.Key: Any] = [.font: valueFont, .foregroundColor: valueColor]

        let labelSize = (title as NSString).size(withAttributes: labelAttr)
        let valueSize = (valueStr as NSString).size(withAttributes: valueAttr)
        let gap: CGFloat = max(4, baseH * 0.05)
        let totalH = labelSize.height + gap + valueSize.height
        let startY = area.midY - totalH * 0.5

        let labelRect = CGRect(x: area.midX - labelSize.width * 0.5, y: startY, width: labelSize.width, height: labelSize.height)
        (title as NSString).draw(in: labelRect, withAttributes: labelAttr)

        let valueRect = CGRect(x: area.midX - valueSize.width * 0.5, y: labelRect.maxY + gap, width: valueSize.width, height: valueSize.height)
        (valueStr as NSString).draw(in: valueRect, withAttributes: valueAttr)
    }
}
