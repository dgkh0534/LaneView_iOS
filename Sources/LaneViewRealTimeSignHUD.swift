import UIKit

// MARK: - Unified Real-Time QCVN 41 Sign HUD (Clean Real-App Frame)

/// Production-clean unified outer dark translucent glass frame wrapping real-time QCVN 41 traffic signs
/// with live meter distances. Deliberately excludes debug FPS/GPS/Pitch bars and red-light countdowns.
final class LaneViewRealTimeSignHUD: UIView {

    private let blurView: UIVisualEffectView
    private let stackView = UIStackView()
    private var lastRenderedBadges: [LV3DSignBadgeModel] = []

    override init(frame: CGRect) {
        let effect = UIBlurEffect(style: .systemChromeMaterialDark)
        self.blurView = UIVisualEffectView(effect: effect)
        super.init(frame: frame)
        setupView()
    }

    required init?(coder: NSCoder) {
        let effect = UIBlurEffect(style: .systemChromeMaterialDark)
        self.blurView = UIVisualEffectView(effect: effect)
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 0.72)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 1.0
        layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        clipsToBounds = false

        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.layer.cornerRadius = 18
        blurView.layer.cornerCurve = .continuous
        blurView.clipsToBounds = true
        addSubview(blurView)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.spacing = 10
        stackView.alignment = .center
        stackView.distribution = .equalSpacing
        blurView.contentView.addSubview(stackView)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 10),
            stackView.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -10),
            stackView.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -8)
        ])

        isHidden = true
    }

    /// Updates the unified outer frame with up to 3 highest-priority real-time QCVN 41 sign badges.
    func update(from snapshot: TelemetrySnapshot) {
        var badges: [LV3DSignBadgeModel] = []

        // 1. Upcoming speed limit (from OSM or AI Vision)
        if let upcomingLimit = snapshot.upcomingSpeedLimitKmh,
           let dist = snapshot.upcomingSpeedLimitDistM,
           dist > 0, dist <= 600 {
            badges.append(LV3DSignBadgeModel(
                id: "up_spd_\(upcomingLimit)_\(dist / 5 * 5)",
                kind: .speedLimit(upcomingLimit),
                title: "\(upcomingLimit)",
                distanceMeters: dist
            ))
        } else if snapshot.speedLimitFromSign {
            badges.append(LV3DSignBadgeModel(
                id: "cur_spd_\(snapshot.speedLimitKmh)",
                kind: .speedLimit(snapshot.speedLimitKmh),
                title: "\(snapshot.speedLimitKmh)",
                distanceMeters: 0
            ))
        }

        // 2. Active gantry board (Giá long môn)
        if let gantry = snapshot.detectedGantryBoards.first {
            badges.append(LV3DSignBadgeModel(
                id: "gantry_\(gantry.id)",
                kind: .gantry(gantry.title),
                title: "LÀN",
                distanceMeters: 60
            ))
        }

        // 3. Nearby speed/red-light enforcement camera (without red-light countdown)
        if let camDist = snapshot.nearbyCameraMeters, camDist > 0, camDist <= 500 {
            badges.append(LV3DSignBadgeModel(
                id: "cam_\(camDist / 10 * 10)",
                kind: .speedCamera,
                title: "CAM",
                distanceMeters: camDist
            ))
        }

        // 4. AI Vision recognized QCVN sign alert (if space remains)
        if badges.count < 3, let signAlert = snapshot.aiSignAlertText, !signAlert.isEmpty {
            let shortTitle = signAlert.count > 6 ? String(signAlert.prefix(6)) : signAlert
            badges.append(LV3DSignBadgeModel(
                id: "ai_sign_\(shortTitle)",
                kind: snapshot.aiSignAlertCategory == 2 ? .noEntry : .laneAllocation(shortTitle),
                title: shortTitle.uppercased(),
                distanceMeters: 45
            ))
        }

        let trimmed = Array(badges.prefix(3))
        guard trimmed != lastRenderedBadges else { return }
        lastRenderedBadges = trimmed

        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        guard !trimmed.isEmpty else {
            isHidden = true
            return
        }

        for badge in trimmed {
            stackView.addArrangedSubview(makeBadgeItemView(badge))
        }
        isHidden = false
    }

    private func makeBadgeItemView(_ badge: LV3DSignBadgeModel) -> UIView {
        let col = UIStackView()
        col.axis = .vertical
        col.alignment = .center
        col.spacing = 4

        let iconBox = UIView()
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.widthAnchor.constraint(equalToConstant: 38).isActive = true
        iconBox.heightAnchor.constraint(equalToConstant: 38).isActive = true

        let lbl = UILabel()
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.textAlignment = .center
        lbl.adjustsFontSizeToFitWidth = true
        lbl.minimumScaleFactor = 0.6

        switch badge.kind {
        case .speedLimit(let kmh):
            iconBox.backgroundColor = .white
            iconBox.layer.cornerRadius = 19
            iconBox.layer.borderWidth = 3.5
            iconBox.layer.borderColor = UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0).cgColor
            lbl.text = "\(kmh)"
            lbl.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .heavy)
            lbl.textColor = UIColor(red: 15/255, green: 23/255, blue: 42/255, alpha: 1.0)

        case .laneAllocation, .gantry:
            iconBox.backgroundColor = UIColor(red: 3/255, green: 105/255, blue: 161/255, alpha: 1.0)
            iconBox.layer.cornerRadius = 9
            iconBox.layer.borderWidth = 1.5
            iconBox.layer.borderColor = UIColor.white.withAlphaComponent(0.9).cgColor
            lbl.text = badge.title
            lbl.font = UIFont.systemFont(ofSize: 10.5, weight: .heavy)
            lbl.textColor = .white

        case .roundabout:
            iconBox.backgroundColor = UIColor(red: 2/255, green: 132/255, blue: 199/255, alpha: 1.0)
            iconBox.layer.cornerRadius = 19
            iconBox.layer.borderWidth = 2.0
            iconBox.layer.borderColor = UIColor.white.cgColor
            lbl.text = "↺"
            lbl.font = UIFont.systemFont(ofSize: 18, weight: .bold)
            lbl.textColor = .white

        case .speedCamera:
            iconBox.backgroundColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0)
            iconBox.layer.cornerRadius = 10
            iconBox.layer.borderWidth = 1.5
            iconBox.layer.borderColor = UIColor.white.cgColor
            lbl.text = "CAM"
            lbl.font = UIFont.systemFont(ofSize: 10.5, weight: .heavy)
            lbl.textColor = .white

        case .noEntry, .noTurn, .noUTurn, .noMoto, .noStopping, .stop:
            iconBox.backgroundColor = UIColor(red: 220/255, green: 38/255, blue: 38/255, alpha: 1.0)
            iconBox.layer.cornerRadius = 19
            iconBox.layer.borderWidth = 2.0
            iconBox.layer.borderColor = UIColor.white.cgColor
            lbl.text = badge.title
            lbl.font = UIFont.systemFont(ofSize: 10, weight: .heavy)
            lbl.textColor = .white

        case .giveWay, .sharpCurve:
            iconBox.backgroundColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1.0)
            iconBox.layer.cornerRadius = 10
            iconBox.layer.borderWidth = 1.5
            iconBox.layer.borderColor = UIColor.white.cgColor
            lbl.text = badge.title
            lbl.font = UIFont.systemFont(ofSize: 10, weight: .heavy)
            lbl.textColor = .white
        }

        iconBox.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            lbl.leadingAnchor.constraint(greaterThanOrEqualTo: iconBox.leadingAnchor, constant: 3),
            lbl.trailingAnchor.constraint(lessThanOrEqualTo: iconBox.trailingAnchor, constant: -3)
        ])

        col.addArrangedSubview(iconBox)

        let distPill = UILabel()
        distPill.font = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        distPill.textColor = UIColor(red: 226/255, green: 232/255, blue: 240/255, alpha: 1.0)
        distPill.text = badge.distanceMeters > 0 ? badge.distanceText : "Hiện tại"
        col.addArrangedSubview(distPill)

        return col
    }
}
