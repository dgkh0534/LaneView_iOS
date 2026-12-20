import UIKit

/// Zero-dependency MJPEG / HTTP-frame dashcam video view for iPhone 7 (iOS 15) & CarPlay CPWindow.
/// Automatically cycles common local dashcam endpoints on 192.168.1.1 (LNKJ_26f360) and renders live frames.
final class DashcamVideoView: UIView, URLSessionDataDelegate {
    private let imageView = UIImageView()
    private let badgeContainer = UIView()
    private let recDot = UIView()
    private let badgeLabel = UILabel()
    private let placeholderLabel = UILabel()

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var buffer = Data()
    private var isStreaming = false
    private var candidateIndex = 0
    private var retryTimer: Timer?

    private let candidateURLs: [String] = [
        "http://192.168.1.1:8080/?action=stream",
        "http://192.168.1.1/?action=stream",
        "http://192.168.1.1/livestream.mjpg",
        "http://192.168.1.1/mjpg/video.mjpg"
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    deinit {
        stopStream()
    }

    private func setupUI() {
        backgroundColor = UIColor(red: 9/255, green: 13/255, blue: 22/255, alpha: 1)
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        placeholderLabel.text = "Chờ video cam LNKJ_26f360\n(192.168.1.1)"
        placeholderLabel.font = .systemFont(ofSize: 11, weight: .medium)
        placeholderLabel.textColor = UIColor(white: 0.65, alpha: 1)
        placeholderLabel.textAlignment = .center
        placeholderLabel.numberOfLines = 0
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)

        badgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        badgeContainer.layer.cornerRadius = 8
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeContainer)

        recDot.backgroundColor = UIColor(red: 1.0, green: 0.28, blue: 0.34, alpha: 1)
        recDot.layer.cornerRadius = 3.5
        recDot.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(recDot)

        badgeLabel.text = "CAM · LIVE"
        badgeLabel.font = .monospacedSystemFont(ofSize: 9.5, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeContainer.addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            placeholderLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),

            badgeContainer.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            badgeContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            badgeContainer.heightAnchor.constraint(equalToConstant: 18),

            recDot.leadingAnchor.constraint(equalTo: badgeContainer.leadingAnchor, constant: 6),
            recDot.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor),
            recDot.widthAnchor.constraint(equalToConstant: 7),
            recDot.heightAnchor.constraint(equalToConstant: 7),

            badgeLabel.leadingAnchor.constraint(equalTo: recDot.trailingAnchor, constant: 5),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeContainer.trailingAnchor, constant: -6),
            badgeLabel.centerYAnchor.constraint(equalTo: badgeContainer.centerYAnchor)
        ])
    }

    func startStream() {
        guard !isStreaming else { return }
        isStreaming = true
        connectCurrentCandidate()
    }

    func stopStream() {
        isStreaming = false
        retryTimer?.invalidate()
        retryTimer = nil
        dataTask?.cancel()
        dataTask = nil
        session?.invalidateAndCancel()
        session = nil
        buffer.removeAll(keepingCapacity: false)
    }

    private func connectCurrentCandidate() {
        guard isStreaming else { return }
        dataTask?.cancel()
        session?.invalidateAndCancel()
        buffer.removeAll(keepingCapacity: false)

        let urlStr = candidateURLs[candidateIndex % candidateURLs.count]
        guard let url = URL(string: urlStr) else { return }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session = s
        let task = s.dataTask(with: url)
        dataTask = task
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        extractJpegFrames()
        if buffer.count > 1_500_000 {
            buffer.removeAll(keepingCapacity: true)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard isStreaming else { return }
        candidateIndex = (candidateIndex + 1) % candidateURLs.count
        DispatchQueue.main.async { [weak self] in
            self?.retryTimer?.invalidate()
            self?.retryTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
                self?.connectCurrentCandidate()
            }
        }
    }

    private func extractJpegFrames() {
        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])

        while let startRange = buffer.range(of: soi),
              let endRange = buffer.range(of: eoi, in: startRange.upperBound..<buffer.endIndex) {
            let frameData = buffer.subdata(in: startRange.lowerBound..<endRange.upperBound)
            buffer.removeSubrange(buffer.startIndex..<endRange.upperBound)
            if let img = UIImage(data: frameData) {
                DispatchQueue.main.async { [weak self] in
                    self?.imageView.image = img
                    self?.placeholderLabel.isHidden = true
                }
            }
        }
    }
}
