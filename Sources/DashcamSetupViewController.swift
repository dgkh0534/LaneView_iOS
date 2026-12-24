import UIKit

/// Native iOS Wi-Fi Dashcam Scanner, Setup & Diagnostic Console (v2.9.0).
/// Supports JASSO JAS-200S+ (`LNKJ_26f360` / `192.168.1.1`), Viidure, Jieli CTP, Novatek MJPEG & RTSP.
final class DashcamSetupViewController: UIViewController, UITextFieldDelegate {

    var onSourceChanged: (() -> Void)?

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let sourceSegment = UISegmentedControl(items: ["Camera sau iPhone", "Dashcam Wi-Fi"])
    private let previewContainer = UIView()
    private let previewImageView = UIImageView()
    private let statusBadge = UILabel()
    private let hostField = UITextField()
    private let customUrlField = UITextField()
    private let scanConnectBtn = UIButton(type: .system)
    private let stopBtn = UIButton(type: .system)
    private let copyLogBtn = UIButton(type: .system)
    private let logTextView = UITextView()

    private var frameObserver: NSObjectProtocol?
    private var stateObserver: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Camera hành trình Wi-Fi"
        view.backgroundColor = AppTheme.sheetBg
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Đóng",
            style: .done,
            target: self,
            action: #selector(closeTapped)
        )

        setupLayout()
        if let gw = DashcamStreamEngine.shared.detectWifiGatewayIp(),
           (hostField.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            hostField.text = gw
            AppTheme.dashcamHost = gw
        }
        syncFromEngine()

        frameObserver = NotificationCenter.default.addObserver(
            forName: DashcamStreamEngine.frameDidUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.previewImageView.image = DashcamStreamEngine.shared.latestPreviewImage
        }
        stateObserver = NotificationCenter.default.addObserver(
            forName: DashcamStreamEngine.stateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncFromEngine()
        }
    }

    deinit {
        if let o = frameObserver { NotificationCenter.default.removeObserver(o) }
        if let o = stateObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 14
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        // 1. Source Switch
        sourceSegment.selectedSegmentIndex = AppTheme.useWifiDashcam ? 1 : 0
        sourceSegment.addTarget(self, action: #selector(sourceSegmentChanged), for: .valueChanged)
        contentStack.addArrangedSubview(makeLabeledBlock(title: "Nguồn hình cho AI ADAS", view: sourceSegment))

        // 2. Live 16:9 Preview
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        previewContainer.layer.cornerRadius = 16
        previewContainer.layer.borderWidth = 1
        previewContainer.layer.borderColor = AppTheme.border.cgColor
        previewContainer.clipsToBounds = true

        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.contentMode = .scaleAspectFit
        previewImageView.backgroundColor = .clear
        previewContainer.addSubview(previewImageView)

        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.font = AppleFont.sf(12, weight: .bold)
        statusBadge.textColor = .white
        statusBadge.textAlignment = .center
        statusBadge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        statusBadge.layer.cornerRadius = 10
        statusBadge.clipsToBounds = true
        statusBadge.text = "  Chưa kết nối  "
        previewContainer.addSubview(statusBadge)

        NSLayoutConstraint.activate([
            previewContainer.heightAnchor.constraint(equalTo: previewContainer.widthAnchor, multiplier: 9.0 / 16.0),
            previewImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            previewImageView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            statusBadge.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 10),
            statusBadge.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -10),
            statusBadge.trailingAnchor.constraint(lessThanOrEqualTo: previewContainer.trailingAnchor, constant: -10),
            statusBadge.heightAnchor.constraint(equalToConstant: 26)
        ])
        contentStack.addArrangedSubview(previewContainer)

        // 3. IP Address + Quick Presets
        styleField(hostField, placeholder: "192.168.1.1", text: AppTheme.dashcamHost, keyboard: .numbersAndPunctuation)
        contentStack.addArrangedSubview(makeLabeledBlock(title: "Địa chỉ IP Camera (Gateway Wi-Fi)", view: hostField))

        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.spacing = 8
        presetRow.distribution = .fillEqually
        let presets: [(String, String)] = [
            ("192.168.1.1", "JASSO / LNKJ"),
            ("192.168.169.1", "Viidure"),
            ("192.168.1.254", "Novatek")
        ]
        for (ip, label) in presets {
            let btn = UIButton(type: .system)
            var cfg = UIButton.Configuration.tinted()
            cfg.title = "\(ip)\n\(label)"
            cfg.titleAlignment = .center
            cfg.cornerStyle = .medium
            cfg.baseForegroundColor = AppTheme.accentCyan
            cfg.baseBackgroundColor = AppTheme.accentCyan.withAlphaComponent(0.14)
            cfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 11, weight: .semibold, rounded: false)
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
            btn.configuration = cfg
            btn.titleLabel?.numberOfLines = 2
            btn.accessibilityIdentifier = ip
            btn.addTarget(self, action: #selector(presetTapped(_:)), for: .touchUpInside)
            presetRow.addArrangedSubview(btn)
        }
        contentStack.addArrangedSubview(presetRow)

        // 4. Optional Custom URL
        styleField(customUrlField, placeholder: "rtsp://... hoặc http://... (để trống để tự dò)", text: AppTheme.dashcamCustomUrl, keyboard: .URL)
        contentStack.addArrangedSubview(makeLabeledBlock(title: "URL thủ công (Tùy chọn)", view: customUrlField))

        // 5. Action Buttons
        var scanCfg = UIButton.Configuration.filled()
        scanCfg.title = "Quét tự động & Kết nối"
        scanCfg.image = UIImage(systemName: "dot.radiowaves.left.and.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        scanCfg.imagePadding = 8
        scanCfg.baseBackgroundColor = AppTheme.accentGreen
        scanCfg.baseForegroundColor = .white
        scanCfg.cornerStyle = .large
        scanCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 15, weight: .bold, rounded: true)
        scanConnectBtn.configuration = scanCfg
        scanConnectBtn.heightAnchor.constraint(equalToConstant: 48).isActive = true
        scanConnectBtn.addTarget(self, action: #selector(scanAndConnectTapped), for: .touchUpInside)
        contentStack.addArrangedSubview(scanConnectBtn)

        let secRow = UIStackView()
        secRow.axis = .horizontal
        secRow.spacing = 10
        secRow.distribution = .fillEqually

        var stopCfg = UIButton.Configuration.filled()
        stopCfg.title = "Ngắt kết nối"
        stopCfg.baseBackgroundColor = AppTheme.subtleBg
        stopCfg.baseForegroundColor = AppTheme.accentRed
        stopCfg.cornerStyle = .large
        stopCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13.5, weight: .semibold, rounded: false)
        stopBtn.configuration = stopCfg
        stopBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        stopBtn.addTarget(self, action: #selector(stopTapped), for: .touchUpInside)

        var copyCfg = UIButton.Configuration.filled()
        copyCfg.title = "Sao chép Log"
        copyCfg.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        copyCfg.imagePadding = 6
        copyCfg.baseBackgroundColor = AppTheme.subtleBg
        copyCfg.baseForegroundColor = AppTheme.accentCyan
        copyCfg.cornerStyle = .large
        copyCfg.titleTextAttributesTransformer = AppleFont.buttonTransformer(size: 13.5, weight: .semibold, rounded: false)
        copyLogBtn.configuration = copyCfg
        copyLogBtn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        copyLogBtn.addTarget(self, action: #selector(copyLogTapped), for: .touchUpInside)

        secRow.addArrangedSubview(stopBtn)
        secRow.addArrangedSubview(copyLogBtn)
        contentStack.addArrangedSubview(secRow)

        // 6. Tip Card
        let tipCard = UIView()
        tipCard.backgroundColor = AppTheme.subtleBg
        tipCard.layer.cornerRadius = 12
        let tipLbl = UILabel()
        tipLbl.translatesAutoresizingMaskIntoConstraints = false
        tipLbl.numberOfLines = 0
        tipLbl.font = AppleFont.sf(12.5, weight: .regular)
        tipLbl.textColor = AppTheme.textSecondary
        let gwHint = DashcamStreamEngine.shared.detectWifiGatewayIp().map { " (Đã phát hiện Gateway Wi-Fi: \($0))" } ?? ""
        tipLbl.text = "Mẹo kết nối JASSO JAS-200S+: Nối Wi-Fi LNKJ_…, đóng hẳn app Viidure, bật quyền Mạng cục bộ cho LaneView rồi bấm \"Quét tự động & Kết nối\"\(gwHint). Ứng dụng sẽ ép đi qua Wi-Fi, tự quét lại cổng sau khi gửi lệnh kích hoạt & tự lưu giao thức chạy được cho các lần sau."
        tipCard.addSubview(tipLbl)
        NSLayoutConstraint.activate([
            tipLbl.topAnchor.constraint(equalTo: tipCard.topAnchor, constant: 10),
            tipLbl.leadingAnchor.constraint(equalTo: tipCard.leadingAnchor, constant: 12),
            tipLbl.trailingAnchor.constraint(equalTo: tipCard.trailingAnchor, constant: -12),
            tipLbl.bottomAnchor.constraint(equalTo: tipCard.bottomAnchor, constant: -10)
        ])
        contentStack.addArrangedSubview(tipCard)

        // 7. Live Diagnostic Console
        logTextView.translatesAutoresizingMaskIntoConstraints = false
        logTextView.isEditable = false
        logTextView.backgroundColor = UIColor(red: 10/255, green: 14/255, blue: 22/255, alpha: 1)
        logTextView.textColor = UIColor(red: 167/255, green: 243/255, blue: 208/255, alpha: 1)
        logTextView.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        logTextView.layer.cornerRadius = 12
        logTextView.layer.borderWidth = 1
        logTextView.layer.borderColor = AppTheme.border.cgColor
        logTextView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        logTextView.heightAnchor.constraint(equalToConstant: 190).isActive = true
        contentStack.addArrangedSubview(makeLabeledBlock(title: "Log chẩn đoán (Port / Jieli CTP / Viidure / RTSP)", view: logTextView))
    }

    private func makeLabeledBlock(title: String, view inner: UIView) -> UIStackView {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = AppleFont.sf(13, weight: .semibold)
        lbl.textColor = AppTheme.textPrimary
        let stack = UIStackView(arrangedSubviews: [lbl, inner])
        stack.axis = .vertical
        stack.spacing = 6
        return stack
    }

    private func styleField(_ tf: UITextField, placeholder: String, text: String, keyboard: UIKeyboardType) {
        tf.placeholder = placeholder
        tf.text = text
        tf.keyboardType = keyboard
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.returnKeyType = .done
        tf.delegate = self
        tf.font = AppleFont.sf(14.5, weight: .medium)
        tf.textColor = AppTheme.textPrimary
        tf.backgroundColor = AppTheme.subtleBg
        tf.layer.cornerRadius = 10
        tf.layer.borderWidth = 1
        tf.layer.borderColor = AppTheme.border.cgColor
        tf.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 42))
        tf.leftViewMode = .always
        tf.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 42))
        tf.rightViewMode = .always
        tf.heightAnchor.constraint(equalToConstant: 42).isActive = true
    }

    private func syncFromEngine() {
        let engine = DashcamStreamEngine.shared
        let st = engine.state
        statusBadge.text = "  \(st.summaryText)  "
        switch st {
        case .streaming:
            statusBadge.backgroundColor = AppTheme.accentGreen.withAlphaComponent(0.90)
        case .failed:
            statusBadge.backgroundColor = AppTheme.accentRed.withAlphaComponent(0.90)
        case .scanning, .connecting:
            statusBadge.backgroundColor = AppTheme.accentCyan.withAlphaComponent(0.88)
        case .idle:
            statusBadge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        }
        if let img = engine.latestPreviewImage {
            previewImageView.image = img
        }
        let logs = engine.diagnosticLogs
        logTextView.text = logs.isEmpty ? "Chưa có log. Bấm \"Quét tự động & Kết nối\" để bắt đầu dò camera…" : logs.joined(separator: "\n")
        if !logs.isEmpty {
            let bottom = NSRange(location: max(0, logTextView.text.count - 1), length: 1)
            logTextView.scrollRangeToVisible(bottom)
        }
    }

    @objc private func sourceSegmentChanged() {
        let useDashcam = (sourceSegment.selectedSegmentIndex == 1)
        AppTheme.useWifiDashcam = useDashcam
        if !useDashcam {
            DashcamStreamEngine.shared.stop()
        }
        onSourceChanged?()
    }

    @objc private func presetTapped(_ sender: UIButton) {
        if let ip = sender.accessibilityIdentifier {
            hostField.text = ip
            AppTheme.dashcamHost = ip
        }
    }

    @objc private func scanAndConnectTapped() {
        view.endEditing(true)
        let host = (hostField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalHost = host.isEmpty ? "192.168.1.1" : host
        let customUrl = (customUrlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        AppTheme.dashcamHost = finalHost
        AppTheme.dashcamCustomUrl = customUrl
        AppTheme.dashcamLastWorkingProto = ""
        AppTheme.dashcamLastWorkingUrl = ""
        AppTheme.useWifiDashcam = true
        sourceSegment.selectedSegmentIndex = 1

        DashcamStreamEngine.shared.clearLogs()
        DashcamStreamEngine.shared.startAutoConnect(host: finalHost, customUrl: customUrl)
        onSourceChanged?()
    }

    @objc private func stopTapped() {
        DashcamStreamEngine.shared.stop()
        onSourceChanged?()
    }

    @objc private func copyLogTapped() {
        UIPasteboard.general.string = DashcamStreamEngine.shared.formattedDiagnosticReport()
        let alert = UIAlertController(title: "Đã sao chép Log", message: "Bạn có thể dán log này để kiểm tra cổng, giao thức và URL stream thực tế của camera.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
