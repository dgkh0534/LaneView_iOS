import UIKit
import MapKit
import CoreLocation

// MARK: - Hybrid Vietnam Full-Screen Search Controller (Photon OSM + Apple MapKit, 100% Apple SF Pro)
enum SearchAssignMode {
    case home
    case work
    case favorite
}

final class WazeSearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, MKLocalSearchCompleterDelegate {

    var onSelectPlace: ((SavedPlaceItem) -> Void)?

    private let assignMode: SearchAssignMode?
    private let userCoord: CLLocationCoordinate2D?
    private let initialQuery: String?

    private let backBtn = UIButton(type: .system)
    private let searchField = UITextField()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let completer = MKLocalSearchCompleter()
    private let hybridSearch = HybridSearchEngine()

    private var appleCompletions: [MKLocalSearchCompletion] = []
    private var photonResults: [HybridSearchResult] = []
    private var mergedResults: [HybridSearchResult] = []
    private var displayedPlaces: [SavedPlaceItem] = []
    private var showingSearchResults = false

    init(assignMode: SearchAssignMode?, userCoord: CLLocationCoordinate2D?, initialQuery: String? = nil) {
        self.assignMode = assignMode
        self.userCoord = userCoord
        self.initialQuery = initialQuery
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AppTheme.sheetBg
        completer.delegate = self
        if let coord = userCoord {
            completer.region = MKCoordinateRegion(center: coord, latitudinalMeters: 30000, longitudinalMeters: 30000)
        }
        setupUI()
        displayedPlaces = PlacesStore.shared.recent
        tableView.reloadData()
        if let q = initialQuery, !q.isEmpty {
            searchField.text = q
            queryChanged()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        searchField.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hybridSearch.cancel()
    }

    private func setupUI() {
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = AppTheme.subtleBg
        bar.layer.cornerRadius = 24
        bar.layer.borderWidth = 1
        bar.layer.borderColor = AppTheme.border.cgColor
        view.addSubview(bar)

        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))?.withRenderingMode(.alwaysTemplate), for: .normal)
        backBtn.tintColor = AppTheme.iconPrimary
        backBtn.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = AppleFont.sf(16, weight: .medium)
        searchField.textColor = AppTheme.textPrimary
        let placeholderText: String
        switch assignMode {
        case .home: placeholderText = "Nhập địa chỉ Nhà của bạn…"
        case .work: placeholderText = "Nhập địa chỉ Cơ quan…"
        case .favorite: placeholderText = "Tìm địa điểm yêu thích để lưu…"
        case .none: placeholderText = "Tìm địa điểm, số nhà, hẻm…"
        }
        searchField.attributedPlaceholder = NSAttributedString(
            string: placeholderText,
            attributes: [.foregroundColor: AppTheme.textSecondary, .font: AppleFont.sf(16, weight: .regular)]
        )
        searchField.clearButtonMode = .whileEditing
        searchField.returnKeyType = .search
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)

        bar.addSubview(backBtn)
        bar.addSubview(searchField)

        let cats: [(String, String, UIColor)] = [
            ("Đã lưu", "bookmark.fill", UIColor.systemOrange),
            ("Xăng", "fuelpump.fill", AppTheme.accentGreen),
            ("Đồ ăn", "fork.knife", AppTheme.accentCyan),
            ("Đỗ xe", "parkingsign.circle.fill", UIColor.systemBlue)
        ]
        let catStack = UIStackView()
        catStack.translatesAutoresizingMaskIntoConstraints = false
        catStack.axis = .horizontal
        catStack.spacing = 8
        catStack.distribution = .fillEqually
        for (idx, item) in cats.enumerated() {
            let btn = UIButton(type: .system)
            var cfg = UIButton.Configuration.plain()
            cfg.title = item.0
            cfg.titleLineBreakMode = .byTruncatingTail
            cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 12, weight: .semibold)
            cfg.baseForegroundColor = AppTheme.textPrimary
            cfg.image = UIImage(systemName: item.1, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))?.withTintColor(item.2, renderingMode: .alwaysOriginal)
            cfg.imagePlacement = .top
            cfg.imagePadding = 6
            btn.configuration = cfg
            btn.backgroundColor = AppTheme.subtleBg
            btn.layer.cornerRadius = 14
            btn.tag = idx
            btn.addTarget(self, action: #selector(categoryTapped(_:)), for: .touchUpInside)
            catStack.addArrangedSubview(btn)
        }
        view.addSubview(catStack)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = AppTheme.sheetBg
        tableView.separatorColor = AppTheme.border
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bar.heightAnchor.constraint(equalToConstant: 46),

            backBtn.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            backBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            backBtn.widthAnchor.constraint(equalToConstant: 36),
            backBtn.heightAnchor.constraint(equalToConstant: 36),

            searchField.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 4),
            searchField.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            catStack.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            catStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            catStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            catStack.heightAnchor.constraint(equalToConstant: 64),

            tableView.topAnchor.constraint(equalTo: catStack.bottomAnchor, constant: 10),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
    }

    @objc private func dismissSelf() {
        dismiss(animated: true)
    }

    @objc private func queryChanged() {
        let q = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            hybridSearch.cancel()
            showingSearchResults = false
            appleCompletions = []
            photonResults = []
            mergedResults = []
            displayedPlaces = PlacesStore.shared.recent
            tableView.reloadData()
        } else {
            showingSearchResults = true
            completer.queryFragment = q
            hybridSearch.searchPhoton(query: q, near: userCoord) { [weak self] osmItems in
                guard let self = self else { return }
                let currentText = (self.searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !currentText.isEmpty else { return }
                self.photonResults = osmItems
                self.rebuildMergedResults()
            }
        }
    }

    private func rebuildMergedResults() {
        var combined: [HybridSearchResult] = []
        var seenTitles = Set<String>()

        // Interleave Photon (OSM Vietnam) and Apple MapKit results, deduplicating by title
        let maxCount = max(photonResults.count, appleCompletions.count)
        for i in 0..<maxCount {
            if i < photonResults.count {
                let p = photonResults[i]
                let key = p.title.lowercased()
                if !seenTitles.contains(key) {
                    seenTitles.insert(key)
                    combined.append(p)
                }
            }
            if i < appleCompletions.count {
                let a = appleCompletions[i]
                let key = a.title.lowercased()
                if !seenTitles.contains(key) {
                    seenTitles.insert(key)
                    combined.append(HybridSearchResult(
                        title: a.title,
                        subtitle: a.subtitle.isEmpty ? "Apple Maps" : a.subtitle,
                        distanceText: nil,
                        coordinate: nil,
                        appleCompletion: a,
                        isOsmSource: false
                    ))
                }
            }
        }

        mergedResults = combined
        tableView.reloadData()
    }

    @objc private func categoryTapped(_ sender: UIButton) {
        switch sender.tag {
        case 0:
            hybridSearch.cancel()
            showingSearchResults = false
            displayedPlaces = PlacesStore.shared.saved
            tableView.reloadData()
        case 1:
            searchPOI("Trạm xăng")
        case 2:
            searchPOI("Quán ăn")
        default:
            searchPOI("Bãi đỗ xe")
        }
    }

    private func searchPOI(_ query: String) {
        searchField.text = query
        queryChanged()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let q = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if let firstOsm = mergedResults.first, let coord = firstOsm.coordinate {
            let place = SavedPlaceItem(
                id: UUID().uuidString,
                name: firstOsm.title,
                address: firstOsm.subtitle,
                latitude: coord.latitude,
                longitude: coord.longitude,
                category: "search"
            )
            dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
            return true
        }
        resolveSearch(query: q)
        return true
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        appleCompletions = completer.results
        rebuildMergedResults()
    }

    private func resolveSearch(query: String) {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let coord = userCoord {
            req.region = MKCoordinateRegion(center: coord, latitudinalMeters: 30000, longitudinalMeters: 30000)
        }
        MKLocalSearch(request: req).start { [weak self] resp, _ in
            guard let self = self, let item = resp?.mapItems.first else { return }
            let coord = item.placemark.coordinate
            let place = SavedPlaceItem(
                id: UUID().uuidString,
                name: item.name ?? query,
                address: item.placemark.title ?? query,
                latitude: coord.latitude,
                longitude: coord.longitude,
                category: "search"
            )
            self.dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return showingSearchResults ? mergedResults.count : displayedPlaces.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SearchCell") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "SearchCell")
        cell.backgroundColor = AppTheme.sheetBg
        cell.contentView.backgroundColor = AppTheme.sheetBg
        cell.textLabel?.textColor = AppTheme.textPrimary
        cell.textLabel?.font = AppleFont.sf(15, weight: .semibold)
        cell.detailTextLabel?.textColor = AppTheme.textSecondary
        cell.detailTextLabel?.font = AppleFont.sf(13, weight: .regular)

        if showingSearchResults {
            let item = mergedResults[indexPath.row]
            cell.textLabel?.text = item.title
            if let dist = item.distanceText {
                cell.detailTextLabel?.text = "\(dist) • \(item.subtitle)"
            } else {
                cell.detailTextLabel?.text = item.subtitle
            }
            cell.imageView?.image = UIImage(systemName: item.isOsmSource ? "mappin.circle.fill" : "mappin.and.ellipse")
            cell.imageView?.tintColor = item.isOsmSource ? AppTheme.accentGreen : AppTheme.accentCyan
        } else {
            let item = displayedPlaces[indexPath.row]
            cell.textLabel?.text = item.name
            cell.detailTextLabel?.text = item.address
            cell.imageView?.image = UIImage(systemName: "clock.arrow.circlepath")
            cell.imageView?.tintColor = AppTheme.accentCyan
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if showingSearchResults {
            let item = mergedResults[indexPath.row]
            if let coord = item.coordinate {
                let place = SavedPlaceItem(
                    id: UUID().uuidString,
                    name: item.title,
                    address: item.subtitle,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: "search"
                )
                dismiss(animated: true) {
                    self.onSelectPlace?(place)
                }
            } else if let comp = item.appleCompletion {
                let req = MKLocalSearch.Request(completion: comp)
                MKLocalSearch(request: req).start { [weak self] resp, _ in
                    guard let self = self, let mapItem = resp?.mapItems.first else { return }
                    let coord = mapItem.placemark.coordinate
                    let place = SavedPlaceItem(
                        id: UUID().uuidString,
                        name: mapItem.name ?? comp.title,
                        address: mapItem.placemark.title ?? comp.subtitle,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        category: "search"
                    )
                    self.dismiss(animated: true) {
                        self.onSelectPlace?(place)
                    }
                }
            }
        } else {
            let place = displayedPlaces[indexPath.row]
            dismiss(animated: true) {
                self.onSelectPlace?(place)
            }
        }
    }
}


// MARK: - Saved Places & Favorites Manager (Nhà, Cơ quan & Địa điểm yêu thích)
final class SavedPlacesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

    var onSelectNavigate: ((SavedPlaceItem) -> Void)?

    private let userCoord: CLLocationCoordinate2D?
    private let currentRoadName: String
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init(userCoord: CLLocationCoordinate2D?, currentRoadName: String) {
        self.userCoord = userCoord
        self.currentRoadName = currentRoadName
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Địa điểm đã lưu"
        view.backgroundColor = .systemGroupedBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Đóng",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus.circle.fill"),
            style: .plain,
            target: self,
            action: #selector(addFavoriteTapped)
        )

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 62
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func addFavoriteTapped() {
        let sheet = UIAlertController(title: "Thêm địa điểm yêu thích", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Tìm địa điểm trên bản đồ", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: .favorite) { item in
                PlacesStore.shared.addFavorite(item)
                self?.tableView.reloadData()
            }
        })
        if let coord = userCoord {
            sheet.addAction(UIAlertAction(title: "Lưu vị trí hiện tại (GPS)", style: .default) { [weak self] _ in
                self?.promptCustomName(title: "Đặt tên địa điểm yêu thích", defaultName: self?.currentRoadName.isEmpty == false ? (self?.currentRoadName ?? "") : "Vị trí hiện tại") { name in
                    let addr = self?.currentRoadName.isEmpty == false
                        ? (self?.currentRoadName ?? "")
                        : String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                    let item = SavedPlaceItem(
                        id: UUID().uuidString,
                        name: name,
                        address: addr,
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        category: "favorite"
                    )
                    PlacesStore.shared.addFavorite(item)
                    self?.tableView.reloadData()
                }
            })
        }
        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    private func presentPlacePicker(mode: SearchAssignMode, completion: @escaping (SavedPlaceItem) -> Void) {
        let searchVC = WazeSearchViewController(assignMode: mode, userCoord: userCoord)
        searchVC.modalPresentationStyle = .fullScreen
        searchVC.overrideUserInterfaceStyle = AppTheme.mode.interfaceStyle
        searchVC.onSelectPlace = { item in
            completion(item)
        }
        present(searchVC, animated: true)
    }

    private func promptCustomName(title: String, defaultName: String, completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = defaultName
            tf.placeholder = "Nhập tên hiển thị…"
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Lưu", style: .default) { _ in
            let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            completion(text)
        })
        alert.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(alert, animated: true)
    }

    private func showEditHomeOrWork(isHome: Bool) {
        let label = isHome ? "Nhà" : "Cơ quan"
        let current = isHome ? PlacesStore.shared.home : PlacesStore.shared.work
        let sheet = UIAlertController(title: "Chỉnh sửa \(label)", message: current?.address, preferredStyle: .actionSheet)

        sheet.addAction(UIAlertAction(title: "Tìm địa chỉ mới", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: isHome ? .home : .work) { item in
                var updated = item
                if updated.name.isEmpty { updated.name = label }
                if isHome { PlacesStore.shared.home = updated } else { PlacesStore.shared.work = updated }
                self?.tableView.reloadData()
            }
        })

        if let coord = userCoord {
            sheet.addAction(UIAlertAction(title: "Dùng vị trí GPS hiện tại", style: .default) { [weak self] _ in
                let addr = self?.currentRoadName.isEmpty == false
                    ? (self?.currentRoadName ?? "")
                    : String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
                let item = SavedPlaceItem(
                    id: isHome ? "home_place" : "work_place",
                    name: label,
                    address: addr,
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    category: isHome ? "home" : "work"
                )
                if isHome { PlacesStore.shared.home = item } else { PlacesStore.shared.work = item }
                self?.tableView.reloadData()
            })
        }

        if let existing = current {
            sheet.addAction(UIAlertAction(title: "Đổi tên hiển thị", style: .default) { [weak self] _ in
                self?.promptCustomName(title: "Đổi tên \(label)", defaultName: existing.name) { newName in
                    var updated = existing
                    updated.name = newName
                    if isHome { PlacesStore.shared.home = updated } else { PlacesStore.shared.work = updated }
                    self?.tableView.reloadData()
                }
            })
            sheet.addAction(UIAlertAction(title: "Xoá địa chỉ \(label)", style: .destructive) { [weak self] _ in
                if isHome { PlacesStore.shared.home = nil } else { PlacesStore.shared.work = nil }
                self?.tableView.reloadData()
            })
        }

        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    private func showEditFavorite(at index: Int) {
        let favs = PlacesStore.shared.saved
        guard index >= 0 && index < favs.count else { return }
        let current = favs[index]
        let sheet = UIAlertController(title: current.name, message: current.address, preferredStyle: .actionSheet)

        sheet.addAction(UIAlertAction(title: "Đổi tên", style: .default) { [weak self] _ in
            self?.promptCustomName(title: "Đổi tên địa điểm", defaultName: current.name) { newName in
                var updated = current
                updated.name = newName
                PlacesStore.shared.updateFavorite(at: index, with: updated)
                self?.tableView.reloadData()
            }
        })
        sheet.addAction(UIAlertAction(title: "Đổi vị trí (Tìm mới)", style: .default) { [weak self] _ in
            self?.presentPlacePicker(mode: .favorite) { newItem in
                PlacesStore.shared.updateFavorite(at: index, with: newItem)
                self?.tableView.reloadData()
            }
        })
        sheet.addAction(UIAlertAction(title: "Xoá khỏi yêu thích", style: .destructive) { [weak self] _ in
            PlacesStore.shared.removeFavorite(at: index)
            self?.tableView.reloadData()
        })
        sheet.addAction(UIAlertAction(title: "Huỷ", style: .cancel))
        present(sheet, animated: true)
    }

    // MARK: - UITableViewDataSource & Delegate
    func numberOfSections(in tableView: UITableView) -> Int {
        return 2
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 0 ? "Nhà & Cơ quan" : "Địa điểm yêu thích"
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 2 }
        let count = PlacesStore.shared.saved.count
        return max(1, count)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.font = AppleFont.sf(15.5, weight: .semibold)
        cell.detailTextLabel?.font = AppleFont.sf(12.5, weight: .regular)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 1

        if indexPath.section == 0 {
            let isHome = (indexPath.row == 0)
            let item = isHome ? PlacesStore.shared.home : PlacesStore.shared.work
            cell.imageView?.image = UIImage(systemName: isHome ? "house.fill" : "briefcase.fill")
            cell.imageView?.tintColor = isHome
                ? UIColor(red: 249/255, green: 115/255, blue: 22/255, alpha: 1)
                : UIColor(red: 217/255, green: 119/255, blue: 6/255, alpha: 1)
            cell.textLabel?.text = isHome ? (item?.name ?? "Nhà") : (item?.name ?? "Cơ quan")
            cell.detailTextLabel?.text = item?.address ?? "Chưa đặt — Chạm để thêm"

            let editBtn = UIButton(type: .system)
            editBtn.setTitle("Sửa", for: .normal)
            editBtn.titleLabel?.font = AppleFont.sf(13.5, weight: .semibold)
            editBtn.sizeToFit()
            editBtn.tag = isHome ? 100 : 101
            editBtn.addTarget(self, action: #selector(editRowTapped(_:)), for: .touchUpInside)
            cell.accessoryView = editBtn
            return cell
        }

        let favs = PlacesStore.shared.saved
        if favs.isEmpty {
            cell.imageView?.image = UIImage(systemName: "plus.circle.fill")
            cell.imageView?.tintColor = UIColor(red: 0/255, green: 153/255, blue: 255/255, alpha: 1)
            cell.textLabel?.text = "Thêm địa điểm yêu thích"
            cell.detailTextLabel?.text = "Lưu quán quen, nhà người thân, bãi gửi xe…"
            cell.accessoryType = .disclosureIndicator
            return cell
        }

        let item = favs[indexPath.row]
        cell.imageView?.image = UIImage(systemName: "star.fill")
        cell.imageView?.tintColor = UIColor(red: 245/255, green: 158/255, blue: 11/255, alpha: 1)
        cell.textLabel?.text = item.name
        cell.detailTextLabel?.text = item.address

        let editBtn = UIButton(type: .system)
        editBtn.setTitle("Sửa", for: .normal)
        editBtn.titleLabel?.font = AppleFont.sf(13.5, weight: .semibold)
        editBtn.sizeToFit()
        editBtn.tag = 200 + indexPath.row
        editBtn.addTarget(self, action: #selector(editRowTapped(_:)), for: .touchUpInside)
        cell.accessoryView = editBtn
        return cell
    }

    @objc private func editRowTapped(_ sender: UIButton) {
        if sender.tag == 100 {
            showEditHomeOrWork(isHome: true)
        } else if sender.tag == 101 {
            showEditHomeOrWork(isHome: false)
        } else if sender.tag >= 200 {
            showEditFavorite(at: sender.tag - 200)
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let isHome = (indexPath.row == 0)
            if let item = (isHome ? PlacesStore.shared.home : PlacesStore.shared.work) {
                dismiss(animated: true) { [weak self] in
                    self?.onSelectNavigate?(item)
                }
            } else {
                showEditHomeOrWork(isHome: isHome)
            }
            return
        }

        let favs = PlacesStore.shared.saved
        if favs.isEmpty {
            addFavoriteTapped()
            return
        }
        let item = favs[indexPath.row]
        dismiss(animated: true) { [weak self] in
            self?.onSelectNavigate?(item)
        }
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        return indexPath.section == 1 && !PlacesStore.shared.saved.isEmpty
    }

    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete && indexPath.section == 1 {
            PlacesStore.shared.removeFavorite(at: indexPath.row)
            tableView.reloadData()
        }
    }
}
