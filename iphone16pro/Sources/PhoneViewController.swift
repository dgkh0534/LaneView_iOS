import UIKit

final class PhoneViewController: UIViewController {
    private let widgetView = SpeedWidgetView()
    private let statusLabel = UILabel()
    private let liveButton = UIButton(type: .system)
    private let demoButton = UIButton(type: .system)
    private var observer: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 9/255, green: 12/255, blue: 18/255, alpha: 1)
        UIApplication.shared.isIdleTimerDisabled = true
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

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    private func setupUI() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16)
        ])

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = UIColor(white: 0.65, alpha: 1)
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(statusLabel)

        widgetView.layer.cornerRadius = 22
        widgetView.clipsToBounds = true
        widgetView.translatesAutoresizingMaskIntoConstraints = false
        widgetView.heightAnchor.constraint(equalToConstant: 230).isActive = true
        stack.addArrangedSubview(widgetView)

        let row = UIStackView(arrangedSubviews: [liveButton, demoButton])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        row.heightAnchor.constraint(equalToConstant: 46).isActive = true
        stack.addArrangedSubview(row)

        liveButton.backgroundColor = UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 0.22)
        liveButton.setTitleColor(UIColor(red: 130/255, green: 242/255, blue: 162/255, alpha: 1), for: .normal)
        liveButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        liveButton.layer.cornerRadius = 12
        liveButton.addTarget(self, action: #selector(onLiveTap), for: .touchUpInside)

        demoButton.backgroundColor = .white
        demoButton.setTitleColor(.black, for: .normal)
        demoButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        demoButton.layer.cornerRadius = 12
        demoButton.addTarget(self, action: #selector(onDemoTap), for: .touchUpInside)
    }

    private func refreshUI() {
        let snap = TelemetryStore.shared.snapshot
        let speedStr = snap.speedKmh.map { "\($0) km/h" } ?? "—"
        statusLabel.text = "GPS: \(speedStr) · \(snap.gpsDetail)"
        liveButton.setTitle(snap.liveActivityRunning ? "Tắt Dynamic Island" : "Bật Dynamic Island", for: .normal)
        demoButton.setTitle(snap.demoMode ? "Tắt xem thử" : "Xem thử (64 km/h)", for: .normal)
    }

    @objc private func onLiveTap() {
        TelemetryStore.shared.toggleLiveActivity()
    }

    @objc private func onDemoTap() {
        TelemetryStore.shared.toggleDemo()
    }
}
