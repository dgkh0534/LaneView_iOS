import UIKit

final class PhoneViewController: UIViewController {
    private let widgetPreview = AdasRoadView()
    private let statusLabel = UILabel()
    private let demoButton = UIButton(type: .system)
    private var observer: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 9/255, green: 12/255, blue: 18/255, alpha: 1)
        setupUI()
        UrbanGpsEngine.shared.start()
        refreshUI()

        observer = NotificationCenter.default.addObserver(
            forName: TelemetryStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshUI()
        }
    }

    deinit {
        if let obs = observer {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func setupUI() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = UIColor(white: 0.68, alpha: 1)
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(statusLabel)

        widgetPreview.layer.cornerRadius = 18
        widgetPreview.clipsToBounds = true
        widgetPreview.translatesAutoresizingMaskIntoConstraints = false
        widgetPreview.heightAnchor.constraint(equalToConstant: 210).isActive = true
        stack.addArrangedSubview(widgetPreview)

        demoButton.backgroundColor = .white
        demoButton.setTitleColor(.black, for: .normal)
        demoButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        demoButton.layer.cornerRadius = 12
        demoButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        demoButton.addTarget(self, action: #selector(onDemoTap), for: .touchUpInside)
        stack.addArrangedSubview(demoButton)
    }

    private func refreshUI() {
        let snap = TelemetryStore.shared.snapshot
        let speedStr = snap.speedKmh.map { "\($0) km/h" } ?? "—"
        statusLabel.text = "GPS: \(speedStr) · \(snap.gpsDetail)"
        demoButton.setTitle(snap.demoMode ? "Tắt xem thử" : "Xem thử (64 km/h)", for: .normal)
    }

    @objc private func onDemoTap() {
        TelemetryStore.shared.toggleDemo()
    }
}
