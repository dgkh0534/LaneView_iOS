import Foundation
import Network

/// Lightweight local Wi-Fi probe for dashcam LNKJ_26f360 (192.168.1.1) on iOS 15+.
final class DashcamDiscovery {
    static let shared = DashcamDiscovery()
    private let queue = DispatchQueue(label: "vn.laneview.carplay.discovery", qos: .userInitiated)
    private var isScanning = false

    private init() {}

    func scan() {
        queue.async { [weak self] in
            guard let self = self, !self.isScanning else { return }
            self.isScanning = true
            TelemetryStore.shared.update {
                $0.scanning = true
                $0.cameraStatus = "Đang dò cam LNKJ_26f360…"
            }

            let host = "192.168.1.1"
            let ports: [(UInt16, String)] = [
                (554, "RTSP"),
                (3333, "JieLi CTP"),
                (80, "HTTP"),
                (8080, "HTTP-Alt")
            ]

            var lines: [String] = ["Dò Wi-Fi cam hành trình (\(host)):"]
            var openPorts: [String] = []

            for (port, name) in ports {
                let ok = self.probeTCP(host: host, port: port, timeout: 0.75)
                lines.append("• \(host):\(port) (\(name)): \(ok ? "MỞ" : "Đóng")")
                if ok { openPorts.append("\(name):\(port)") }
            }

            let connected = !openPorts.isEmpty
            let summary = connected
                ? "Tìm thấy cam tại \(host) (\(openPorts.joined(separator: ", ")))"
                : "Chưa thấy cam \(host) — hãy nối Wi-Fi LNKJ_26f360"

            TelemetryStore.shared.update {
                $0.scanning = false
                $0.cameraConnected = connected
                $0.cameraStatus = connected ? "Đã thấy cam (\(openPorts.first ?? ""))" : "Chưa kết nối cam"
                $0.discoverySummary = summary
                $0.discoveryLog = lines.joined(separator: "\n")
            }
            self.isScanning = false
        }
    }

    private func probeTCP(host: String, port: UInt16, timeout: TimeInterval) -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let sem = DispatchSemaphore(value: 0)
        var succeeded = false
        var finished = false
        let stateLock = NSLock()

        conn.stateUpdateHandler = { state in
            stateLock.lock()
            defer { stateLock.unlock() }
            if finished { return }
            switch state {
            case .ready:
                succeeded = true
                finished = true
                sem.signal()
            case .failed, .cancelled:
                finished = true
                sem.signal()
            default:
                break
            }
        }
        conn.start(queue: DispatchQueue.global(qos: .utility))
        _ = sem.wait(timeout: .now() + timeout)
        conn.cancel()
        return succeeded
    }
}
