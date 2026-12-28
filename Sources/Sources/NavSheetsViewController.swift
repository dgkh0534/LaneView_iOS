import UIKit
import MapKit
import CoreLocation

/// Native iOS Sheet showing all upcoming turn-by-turn maneuver steps along the active route.
final class UpcomingTurnsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let destinationName: String
    private let steps: [NavRouteStep]
    private let activeStepIndex: Int
    var onOpenAlongRouteStops: (() -> Void)?

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init(destinationName: String, steps: [NavRouteStep], activeStepIndex: Int) {
        self.destinationName = destinationName
        self.steps = steps
        self.activeStepIndex = activeStepIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.sheetBg

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        let titleLbl = UILabel()
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.text = "Lộ trình đến \(destinationName)"
        titleLbl.font = AppleFont.rounded(17, weight: .bold)
        titleLbl.textColor = AppTheme.textPrimary
        titleLbl.lineBreakMode = .byTruncatingTail

        let stopsBtn = UIButton(type: .system)
        var sCfg = UIButton.Configuration.filled()
        sCfg.title = "Dọc tuyến"
        sCfg.image = UIImage(systemName: "fuelpump.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        sCfg.imagePadding = 5
        sCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 12.5, weight: .semibold, rounded: true)
        sCfg.cornerStyle = .capsule
        sCfg.baseBackgroundColor = AppTheme.accentCyan
        sCfg.baseForegroundColor = .white
        sCfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        stopsBtn.configuration = sCfg
        stopsBtn.translatesAutoresizingMaskIntoConstraints = false
        stopsBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        stopsBtn.addTarget(self, action: #selector(stopsTapped), for: .touchUpInside)

        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        closeBtn.tintColor = AppTheme.textSecondary
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        header.addSubview(titleLbl)
        header.addSubview(stopsBtn)
        header.addSubview(closeBtn)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 56
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "StepCell")
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            header.heightAnchor.constraint(equalToConstant: 36),

            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 28),
            closeBtn.heightAnchor.constraint(equalToConstant: 28),

            stopsBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),
            stopsBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            titleLbl.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: stopsBtn.leadingAnchor, constant: -8),
            titleLbl.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func stopsTapped() {
        dismiss(animated: true) { [weak self] in
            self?.onOpenAlongRouteStops?()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return max(1, steps.count)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "StepCell", for: indexPath)
        cell.selectionStyle = .none
        cell.backgroundColor = AppTheme.cardBg

        var cfg = cell.defaultContentConfiguration()
        if steps.isEmpty {
            cfg.text = "Đi thẳng theo lộ trình hiện tại"
            cfg.textProperties.font = AppleFont.sf(14, weight: .medium)
            cfg.textProperties.color = AppTheme.textSecondary
            cell.contentConfiguration = cfg
            return cell
        }

        let step = steps[indexPath.row]
        let isCurrent = (indexPath.row == activeStepIndex)
        let isPassed = (indexPath.row < activeStepIndex)

        let distStr = step.distanceM >= 1000
            ? String(format: "%.1f km", step.distanceM / 1000.0)
            : "\(max(10, Int(step.distanceM.rounded()))) m"

        cfg.text = step.instructions
        cfg.secondaryText = isCurrent ? "Bước hiện tại • \(distStr)" : distStr
        cfg.textProperties.font = AppleFont.sf(14.5, weight: isCurrent ? .bold : .medium)
        cfg.textProperties.color = isPassed ? AppTheme.textSecondary.withAlphaComponent(0.55) : AppTheme.textPrimary
        cfg.textProperties.numberOfLines = 2
        cfg.secondaryTextProperties.font = AppleFont.sf(12.5, weight: .semibold)
        cfg.secondaryTextProperties.color = isCurrent ? AppTheme.accentCyan : AppTheme.textSecondary

        let sym = symbolForInstruction(step.instructions)
        cfg.image = UIImage(systemName: sym, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold))
        cfg.imageProperties.tintColor = isCurrent ? AppTheme.accentCyan : (isPassed ? AppTheme.textSecondary.withAlphaComponent(0.45) : AppTheme.iconPrimary)

        cell.contentConfiguration = cfg
        return cell
    }

    private func symbolForInstruction(_ instructions: String) -> String {
        let lower = instructions.lowercased()
        if lower.contains("u-turn") || lower.contains("quay đầu") { return "arrow.uturn.left" }
        if lower.contains("left") || lower.contains("trái") { return "arrow.turn.up.left" }
        if lower.contains("right") || lower.contains("phải") { return "arrow.turn.up.right" }
        return "arrow.up"
    }
}

/// Native iOS Sheet to find quick pit stops (Gas, Parking, Food, Repair) along the route or nearby.
final class AlongRouteStopsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    private let query: String
    private let titleText: String
    private let searchCenter: CLLocationCoordinate2D
    var onSelectStop: ((SavedPlaceItem) -> Void)?

    private var results: [(SavedPlaceItem, Double)] = []
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLbl = UILabel()

    init(query: String, titleText: String, searchCenter: CLLocationCoordinate2D) {
        self.query = query
        self.titleText = titleText
        self.searchCenter = searchCenter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.sheetBg

        let titleLbl = UILabel()
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.text = titleText
        titleLbl.font = AppleFont.rounded(18, weight: .bold)
        titleLbl.textColor = AppTheme.textPrimary

        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        closeBtn.tintColor = AppTheme.textSecondary
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()

        statusLbl.translatesAutoresizingMaskIntoConstraints = false
        statusLbl.text = "Đang tìm quanh tuyến đường…"
        statusLbl.font = AppleFont.sf(14, weight: .medium)
        statusLbl.textColor = AppTheme.textSecondary
        statusLbl.textAlignment = .center

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "StopCell")

        view.addSubview(titleLbl)
        view.addSubview(closeBtn)
        view.addSubview(tableView)
        view.addSubview(spinner)
        view.addSubview(statusLbl)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            titleLbl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -10),

            closeBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            closeBtn.widthAnchor.constraint(equalToConstant: 28),
            closeBtn.heightAnchor.constraint(equalToConstant: 28),

            tableView.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -18),
            statusLbl.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 8),
            statusLbl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLbl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])

        runSearch()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    private func runSearch() {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        req.region = MKCoordinateRegion(center: searchCenter, latitudinalMeters: 5000, longitudinalMeters: 5000)
        MKLocalSearch(request: req).start { [weak self] resp, _ in
            guard let self = self else { return }
            self.spinner.stopAnimating()
            let originLoc = CLLocation(latitude: self.searchCenter.latitude, longitude: self.searchCenter.longitude)
            let items: [(SavedPlaceItem, Double)] = (resp?.mapItems ?? []).compactMap { mi in
                guard let name = mi.name, !name.isEmpty else { return nil }
                let coord = mi.placemark.coordinate
                let dist = originLoc.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
                let addr = [mi.placemark.thoroughfare, mi.placemark.subLocality, mi.placemark.locality]
                    .compactMap { $0 }.joined(separator: ", ")
                let item = SavedPlaceItem(
                    id: UUID().uuidString,
                    name: name,
                    address: addr.isEmpty ? "Điểm dừng dọc tuyến" : addr,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: self.titleText
                )
                return (item, dist)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(10)
            .map { $0 }

            self.results = items
            self.statusLbl.isHidden = !items.isEmpty
            if items.isEmpty {
                self.statusLbl.text = "Không tìm thấy địa điểm phù hợp gần tuyến."
            }
            self.tableView.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return results.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "StopCell", for: indexPath)
        cell.backgroundColor = AppTheme.cardBg
        let (item, distM) = results[indexPath.row]
        let distStr = distM >= 1000 ? String(format: "%.1f km", distM / 1000.0) : "\(Int(distM.rounded())) m"

        var cfg = cell.defaultContentConfiguration()
        cfg.text = item.name
        cfg.secondaryText = "\(distStr) • \(item.address)"
        cfg.textProperties.font = AppleFont.sf(15, weight: .semibold)
        cfg.textProperties.color = AppTheme.textPrimary
        cfg.secondaryTextProperties.font = AppleFont.sf(12.5, weight: .regular)
        cfg.secondaryTextProperties.color = AppTheme.textSecondary
        cfg.image = UIImage(systemName: "mappin.and.ellipse", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        cfg.imageProperties.tintColor = AppTheme.accentCyan
        cell.contentConfiguration = cfg
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let selected = results[indexPath.row].0
        dismiss(animated: true) { [weak self] in
            self?.onSelectStop?(selected)
        }
    }
}
