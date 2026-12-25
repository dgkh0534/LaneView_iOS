import UIKit

/// Minimal OLED / CarPlay Speed + Minimum Safe Distance Widget (zero logo, live GPS only).
/// Works seamlessly on iPhone 16 Pro (ProMotion OLED) and Apple CarPlay (full & Dashboard).
final class SpeedWidgetView: UIView {

    private var observer: NSObjectProtocol?
    private let bgColor = UIColor(red: 9/255, green: 12/255, blue: 18/255, alpha: 1)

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
        let activeSpeedKmh: Int? = snap.speedKmh
        let minSafeM = SafeDistanceCalc.minSafeDistanceM(for: activeSpeedKmh)

        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(rect)

        let safe = rect.inset(by: safeAreaInsets)
        let pad = min(max(min(safe.width, safe.height) * 0.06, 10), 22)
        let cardRect = safe.insetBy(dx: pad, dy: pad)
        guard cardRect.width > 20, cardRect.height > 20 else { return }

        let cornerRadius = min(24, min(cardRect.width, cardRect.height) * 0.16)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: cornerRadius)

        let isOverspeed = (activeSpeedKmh ?? 0) > snap.speedLimitKmh && (activeSpeedKmh ?? 0) > 0
        let isCriticalAlert = snap.fcwWarning || snap.pedestrianWarning
        var alertBanner: String? = nil
        var alertColor = UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1)
        if snap.fcwWarning {
            alertBanner = "CẢNH BÁO VA CHẠM!"
            alertColor = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
        } else if snap.pedestrianWarning {
            alertBanner = "NGƯỜI ĐI BỘ PHÍA TRƯỚC!"
            alertColor = UIColor(red: 234/255, green: 88/255, blue: 12/255, alpha: 1)
        } else if snap.aiTrafficLightState == "Đỏ" {
            alertBanner = "Đèn đỏ phía trước"
            alertColor = UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
        } else if snap.leadVehicleBraking {
            alertBanner = "Xe trước đang phanh"
            alertColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        } else if let cam = snap.nearbyCameraMeters, cam <= 500 {
            alertBanner = snap.nearbyCameraIsRedLight ? "Camera đèn đỏ • \(cam)m" : "Camera tốc độ • \(cam)m"
            alertColor = UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1)
        } else if let minSpd = snap.minSpeedLimitKmh, let cur = activeSpeedKmh, cur > 0 && cur < minSpd {
            alertBanner = "Dưới tốc độ tối thiểu \(minSpd) km/h"
            alertColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        } else if let board = snap.detectedGantryBoards.first {
            alertBanner = board.isExpresswayGreen ? "Cao tốc: \(board.title)" : "Chỉ dẫn: \(board.title)"
            alertColor = board.isExpresswayGreen
                ? UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
                : UIColor(red: 14/255, green: 165/255, blue: 233/255, alpha: 1)
        } else if snap.navTurnDirection != 0, let d = snap.navTurnDistanceMeters, d <= 300 {
            alertBanner = (snap.navTurnDirection < 0 ? "Rẽ trái • " : "Rẽ phải • ") + "\(d)m"
            alertColor = UIColor(red: 16/255, green: 185/255, blue: 129/255, alpha: 1)
        }

        ctx.saveGState()
        ctx.setFillColor(UIColor(red: 16/255, green: 21/255, blue: 31/255, alpha: 1).cgColor)
        ctx.addPath(cardPath.cgPath)
        ctx.fillPath()
        if isCriticalAlert || isOverspeed {
            ctx.setStrokeColor(UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 0.90).cgColor)
            ctx.setLineWidth(3.5)
            ctx.addPath(cardPath.cgPath)
            ctx.strokePath()
        } else if alertBanner != nil {
            ctx.setStrokeColor(alertColor.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(2.5)
            ctx.addPath(cardPath.cgPath)
            ctx.strokePath()
        }
        ctx.restoreGState()

        let hasBanner = (alertBanner != nil)
        let bannerH: CGFloat = hasBanner ? max(28, min(40, cardRect.height * 0.16)) : 0
        let contentRect = CGRect(
            x: cardRect.minX,
            y: cardRect.minY,
            width: cardRect.width,
            height: max(30, cardRect.height - (hasBanner ? bannerH + 10 : 0))
        )

        let isWide = contentRect.width >= contentRect.height * 1.35
        let speedStr = activeSpeedKmh.map { "\($0)" } ?? "—"
        let speedMuted = (activeSpeedKmh == nil || activeSpeedKmh == 0)
        let distValueStr = minSafeM.map { "\($0) m" } ?? "—"
        let distTitle = snap.sectionAverageSpeedKmh.map { "TB đoạn: \($0) km/h" } ?? "Khoảng cách tối thiểu"

        let speedColor: UIColor = (isOverspeed || isCriticalAlert)
            ? UIColor(red: 239/255, green: 68/255, blue: 68/255, alpha: 1)
            : (speedMuted ? UIColor.white.withAlphaComponent(0.45) : UIColor.white)
        let unitColor = UIColor.white.withAlphaComponent(0.60)
        let distColor = (minSafeM != nil)
            ? UIColor(red: 64/255, green: 224/255, blue: 136/255, alpha: 1)
            : UIColor.white.withAlphaComponent(0.45)
        let labelColor = UIColor.white.withAlphaComponent(0.65)

        if isWide {
            let leftRect = CGRect(x: contentRect.minX, y: contentRect.minY, width: contentRect.width * 0.44, height: contentRect.height)
            let midRect = CGRect(x: contentRect.minX + contentRect.width * 0.44, y: contentRect.minY, width: contentRect.width * 0.16, height: contentRect.height)
            let rightRect = CGRect(x: contentRect.minX + contentRect.width * 0.60, y: contentRect.minY, width: contentRect.width * 0.40, height: contentRect.height)

            ctx.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(
                x: rightRect.minX - 0.5,
                y: contentRect.minY + contentRect.height * 0.18,
                width: 1,
                height: contentRect.height * 0.64
            ))

            drawSpeedBlock(in: leftRect, speedStr: speedStr, speedColor: speedColor, unitColor: unitColor)
            drawQcvnSignBadges(in: midRect, maxLimit: snap.speedLimitKmh, minLimit: snap.minSpeedLimitKmh, vertical: true)
            drawMinDistanceBlock(in: rightRect, title: distTitle, valueStr: distValueStr, labelColor: labelColor, valueColor: distColor)
        } else {
            let topRect = CGRect(x: contentRect.minX, y: contentRect.minY, width: contentRect.width, height: contentRect.height * 0.52)
            let botRect = CGRect(x: contentRect.minX, y: contentRect.minY + contentRect.height * 0.52, width: contentRect.width, height: contentRect.height * 0.48)

            ctx.setFillColor(UIColor.white.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(
                x: contentRect.minX + contentRect.width * 0.14,
                y: topRect.maxY - 0.5,
                width: contentRect.width * 0.72,
                height: 1
            ))

            drawSpeedBlock(in: topRect, speedStr: speedStr, speedColor: speedColor, unitColor: unitColor)
            let signArea = CGRect(x: topRect.maxX - min(96, topRect.width * 0.30), y: topRect.minY + 10, width: min(86, topRect.width * 0.26), height: min(56, topRect.height * 0.42))
            drawQcvnSignBadges(in: signArea, maxLimit: snap.speedLimitKmh, minLimit: snap.minSpeedLimitKmh, vertical: false)
            drawMinDistanceBlock(in: botRect, title: distTitle, valueStr: distValueStr, labelColor: labelColor, valueColor: distColor)
        }

        if let text = alertBanner {
            let padX: CGFloat = max(12, cardRect.width * 0.04)
            let stripRect = CGRect(x: cardRect.minX + padX, y: cardRect.maxY - bannerH - 8, width: cardRect.width - padX * 2, height: bannerH)
            ctx.saveGState()
            ctx.setFillColor(alertColor.withAlphaComponent(0.92).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: stripRect, cornerRadius: bannerH * 0.5).cgPath)
            ctx.fillPath()
            let font = UIFont.systemFont(ofSize: max(12, min(17, bannerH * 0.48)), weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
            let sz = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: stripRect.midX - sz.width * 0.5, y: stripRect.midY - sz.height * 0.5), withAttributes: attrs)
            ctx.restoreGState()
        }
    }

    private func drawQcvnSignBadges(in area: CGRect, maxLimit: Int, minLimit: Int?, vertical: Bool) {
        guard let ctx = UIGraphicsGetCurrentContext(), area.width > 24, area.height > 24 else { return }
        let baseD = min(vertical ? area.width * 0.82 : area.height * 0.86, 54)
        let d = max(26, baseD)
        let gap: CGFloat = 6

        func drawCircle(center: CGPoint, diameter: CGFloat, value: Int, isMin: Bool) {
            let r = CGRect(x: center.x - diameter * 0.5, y: center.y - diameter * 0.5, width: diameter, height: diameter)
            ctx.saveGState()
            if isMin {
                ctx.setFillColor(UIColor(red: 29/255, green: 78/255, blue: 216/255, alpha: 1).cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(max(2, diameter * 0.08))
                ctx.strokeEllipse(in: r.insetBy(dx: diameter * 0.04, dy: diameter * 0.04))
            } else {
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1).cgColor)
                ctx.setLineWidth(max(2.6, diameter * 0.115))
                ctx.strokeEllipse(in: r.insetBy(dx: diameter * 0.055, dy: diameter * 0.055))
            }
            let str = "\(value)" as NSString
            let font = UIFont.monospacedDigitSystemFont(ofSize: max(10, diameter * (value >= 100 ? 0.34 : 0.41)), weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isMin ? UIColor.white : UIColor.black]
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: center.x - sz.width * 0.5, y: center.y - sz.height * 0.5), withAttributes: attrs)
            ctx.restoreGState()
        }

        if let minLim = minLimit {
            if vertical {
                drawCircle(center: CGPoint(x: area.midX, y: area.midY - d * 0.5 - gap * 0.5), diameter: d, value: maxLimit, isMin: false)
                drawCircle(center: CGPoint(x: area.midX, y: area.midY + d * 0.5 + gap * 0.5), diameter: d * 0.92, value: minLim, isMin: true)
            } else {
                let smallD = min(d, (area.width - gap) * 0.48)
                drawCircle(center: CGPoint(x: area.midX - smallD * 0.5 - gap * 0.5, y: area.midY), diameter: smallD, value: maxLimit, isMin: false)
                drawCircle(center: CGPoint(x: area.midX + smallD * 0.5 + gap * 0.5, y: area.midY), diameter: smallD * 0.92, value: minLim, isMin: true)
            }
        } else {
            drawCircle(center: CGPoint(x: area.midX, y: area.midY), diameter: d, value: maxLimit, isMin: false)
        }
    }

    private func drawSpeedBlock(in area: CGRect, speedStr: String, speedColor: UIColor, unitColor: UIColor) {
        let baseH = min(area.height, area.width * 0.9)
        let speedFont = UIFont.monospacedDigitSystemFont(ofSize: max(28, min(96, baseH * 0.54)), weight: .bold)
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
        let valueFont = UIFont.monospacedDigitSystemFont(ofSize: max(24, min(72, baseH * 0.42)), weight: .bold)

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
