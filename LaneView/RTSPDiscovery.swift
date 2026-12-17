import Foundation
import Network
import Darwin

// On-device local-network RTSP auto-discovery and diagnostic log collector for JASSO
// and similar Wi-Fi dashcams. Uses only Apple Network + Darwin SDKs (no extra pods).
// Strictly bounded to Wi-Fi gateway/AP candidates and read-only RTSP/HTTP probes.

@MainActor
final class RTSPDiscovery: ObservableObject {
    @Published private(set) var scanning = false
    @Published private(set) var progress = ""
    @Published private(set) var foundURL: URL?
    @Published private(set) var logText = ""
    @Published private(set) var summary = ""

    private var task: Task<Void, Never>?

    private static let probePorts: [UInt16] = [554, 8554, 80, 8080, 1935]
    private static let rtspPaths: [String] = [
        "/live",
        "/stream",
        "/livestream/12",
        "/livestream/11",
        "/live/ch00_0",
        "/live/ch0",
        "/h264",
        "/movie/live",
        "/video",
        "/ch0_0.h264",
        "/11",
        "/12",
        "/"
    ]

    func cancel() {
        task?.cancel()
        task = nil
        if scanning {
            scanning = false
            progress = "Đã hủy dò camera"
        }
    }

    func scan(preferredInput: String, onFound: @escaping (URL) -> Void) {
        cancel()
        scanning = true
        foundURL = nil
        summary = ""
        progress = "Đang kiểm tra Wi-Fi cục bộ…"
        logText = ""

        let preferredHost = Self.extractHost(from: preferredInput)
        task = Task { [weak self] in
            guard let self else { return }
            let result = await self.runDiscovery(preferredHost: preferredHost)
            guard !Task.isCancelled else { return }
            self.scanning = false
            self.foundURL = result.foundURL
            self.logText = result.log
            self.summary = result.summary
            self.progress = result.summary
            if let url = result.foundURL {
                onFound(url)
            }
        }
    }

    private struct DiscoveryResult {
        let foundURL: URL?
        let summary: String
        let log: String
    }

    private func runDiscovery(preferredHost: String?) async -> DiscoveryResult {
        var lines: [String] = []
        let stamp = ISO8601DateFormatter().string(from: Date())
        lines.append("=== LaneView RTSP Discovery Log ===")
        lines.append("Thời gian: \(stamp)")

        let wifi = Self.wifiIPv4()
        if let wifi = wifi {
            lines.append("Wi-Fi iPhone (\(wifi.name)): \(wifi.ip) (mask \(wifi.mask))")
        } else {
            lines.append("Wi-Fi iPhone (en0): Không phát hiện IPv4 — kiểm tra đã kết nối Wi-Fi cam JASSO chưa")
        }

        let hosts = Self.candidateHosts(wifi: wifi, preferredHost: preferredHost)
        lines.append("Host kiểm tra: \(hosts.joined(separator: ", "))")

        var discoveredURL: URL?
        var authRequiredURL: URL?
        var anyOpenPort = false
        var httpFound = false

        for host in hosts {
            if Task.isCancelled { break }
            progress = "Đang quét cổng \(host)…"
            let openPorts = await Self.scanPorts(host: host, ports: Self.probePorts)
            if openPorts.isEmpty {
                lines.append("[\(host)] Không có cổng phản hồi (554/8554/80/8080/1935)")
                continue
            }
            anyOpenPort = true
            let portList = openPorts.map(String.init).joined(separator: ", ")
            lines.append("[\(host)] Cổng mở: \(portList)")

            // Probe RTSP ports first.
            for port in openPorts where port == 554 || port == 8554 {
                if Task.isCancelled { break }
                progress = "Đang thử RTSP \(host):\(port)…"
                if let opt = await Self.sendRTSP(host: host, port: port, method: "OPTIONS", path: "/") {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                } else {
                    lines.append("  [RTSP OPTIONS :\(port)] Không phản hồi RTSP")
                }

                for path in Self.rtspPaths {
                    if Task.isCancelled { break }
                    let displayURL = "rtsp://\(host):\(port)\(path)"
                    progress = "Đang thử \(displayURL)…"
                    guard let resp = await Self.sendRTSP(host: host, port: port, method: "DESCRIBE", path: path) else {
                        continue
                    }
                    let codecNote = resp.videoCodec.map { " (\($0))" } ?? ""
                    lines.append("  [DESCRIBE \(path)] \(resp.statusLine)\(codecNote)")
                    if resp.statusCode == 200 {
                        if let valid = URL(string: displayURL) {
                            discoveredURL = valid
                            break
                        }
                    } else if resp.statusCode == 401 && authRequiredURL == nil {
                        authRequiredURL = URL(string: displayURL)
                        if let auth = resp.wwwAuth {
                            lines.append("  [Auth] \(auth)")
                        }
                    }
                }
                if discoveredURL != nil { break }
            }
            if discoveredURL != nil { break }

            // Read-only HTTP fingerprint when RTSP wasn't confirmed (helps identify Novatek/HiSilicon CGI cameras).
            for port in openPorts where port == 80 || port == 8080 {
                if Task.isCancelled { break }
                httpFound = true
                progress = "Đang lấy log HTTP \(host):\(port)…"
                for path in ["/", "/?custom=1&cmd=3014", "/cgi-bin/hisnet/getdeviceattr.cgi"] {
                    if let http = await Self.sendHTTPGet(host: host, port: port, path: path) {
                        lines.append("  [HTTP :\(port) \(path)] \(http.statusLine)\(http.server.map { " | Server: \($0)" } ?? "")")
                        if !http.snippet.isEmpty {
                            lines.append("    Body: \(http.snippet)")
                        }
                    }
                }
            }
        }

        let summaryText: String
        if let found = discoveredURL {
            summaryText = "Tìm thấy \(found.absoluteString) — đang tự kết nối"
            lines.append("KẾT QUẢ: THÀNH CÔNG -> \(found.absoluteString)")
        } else if let authURL = authRequiredURL {
            summaryText = "Cam mở RTSP tại \(authURL.absoluteString) nhưng yêu cầu mật khẩu"
            lines.append("KẾT QUẢ: CẦN XÁC THỰC (401) -> \(authURL.absoluteString)")
        } else if httpFound {
            summaryText = "Tìm thấy cổng HTTP của cam nhưng chưa mở RTSP — sao chép log để kiểm tra"
            lines.append("KẾT QUẢ: CHỈ THẤY HTTP, CHƯA THẤY LUỒNG RTSP 200 OK")
        } else if !anyOpenPort {
            summaryText = wifi == nil
                ? "Chưa kết nối Wi-Fi camera JASSO"
                : "Không thấy cổng camera mở · kiểm tra Wi-Fi JASSO và quyền Mạng cục bộ"
            lines.append("KẾT QUẢ: KHÔNG CÓ CỔNG PHẢN HỒI")
        } else {
            summaryText = "Chưa dò ra luồng RTSP phù hợp — sao chép log để phân tích"
            lines.append("KẾT QUẢ: KHÔNG TÌM THẤY ĐƯỜNG DẪN RTSP HỢP LỆ")
        }

        return DiscoveryResult(
            foundURL: discoveredURL,
            summary: summaryText,
            log: lines.joined(separator: "\n")
        )
    }

    // MARK: - Wi-Fi IPv4 Inspection

    private struct InterfaceInfo {
        let name: String
        let ip: String
        let mask: String
        let prefix3: String?
    }

    private static func wifiIPv4() -> InterfaceInfo? {
        var addrList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrList) == 0, let first = addrList else { return nil }
        defer { freeifaddrs(addrList) }

        var fallback: InterfaceInfo?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let up = (flags & IFF_UP) != 0
            let loopback = (flags & IFF_LOOPBACK) != 0
            if up && !loopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               let namePtr = current.pointee.ifa_name {
                let name = String(cString: namePtr)
                let ip = ipv4String(addr)
                let mask = current.pointee.ifa_netmask.flatMap(ipv4String) ?? "255.255.255.0"
                if let ip = ip, !ip.hasPrefix("169.254.") {
                    let parts = ip.split(separator: ".")
                    let prefix3 = parts.count == 4 ? "\(parts[0]).\(parts[1]).\(parts[2])" : nil
                    let info = InterfaceInfo(name: name, ip: ip, mask: mask, prefix3: prefix3)
                    if name == "en0" { return info }
                    if fallback == nil && name.hasPrefix("en") { fallback = info }
                }
            }
            cursor = current.pointee.ifa_next
        }
        return fallback
    }

    private static func ipv4String(_ addr: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let res = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
        return res == 0 ? String(cString: host) : nil
    }

    private static func extractHost(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host
        }
        if let url = URL(string: "rtsp://\(trimmed)"), let host = url.host, !host.isEmpty {
            return host
        }
        return nil
    }

    private static func candidateHosts(wifi: InterfaceInfo?, preferredHost: String?) -> [String] {
        var list: [String] = []
        func appendUnique(_ host: String?) {
            guard let h = host, !h.isEmpty, h != wifi?.ip, !list.contains(h) else { return }
            list.append(h)
        }
        appendUnique(preferredHost)
        if let prefix = wifi?.prefix3 {
            appendUnique("\(prefix).1")
            appendUnique("\(prefix).254")
        }
        for common in ["192.168.1.254", "192.168.1.1", "192.168.169.1", "192.168.0.1", "192.168.42.1"] {
            appendUnique(common)
        }
        return Array(list.prefix(6))
    }

    // MARK: - Bounded Network Probes

    private final class OnceGate {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private static func scanPorts(host: String, ports: [UInt16]) async -> [UInt16] {
        var open: [UInt16] = []
        await withTaskGroup(of: (UInt16, Bool).self) { group in
            for port in ports {
                group.addTask {
                    let ok = await probeTCP(host: host, port: port, timeout: 0.85)
                    return (port, ok)
                }
            }
            for await (port, ok) in group where ok {
                open.append(port)
            }
        }
        return ports.filter { open.contains($0) }
    }

    private static func probeTCP(host: String, port: UInt16, timeout: TimeInterval) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { cont in
            let gate = OnceGate()
            let queue = DispatchQueue(label: "vn.laneview.discovery.tcp.\(port)", qos: .utility)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

            func finish(_ value: Bool) {
                guard gate.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: value)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(false)
            }
        }
    }

    private static func exchangeText(host: String, port: UInt16, request: String, timeout: TimeInterval) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let payload = request.data(using: .utf8) else {
            return nil
        }
        return await withCheckedContinuation { cont in
            let gate = OnceGate()
            let queue = DispatchQueue(label: "vn.laneview.discovery.io.\(port)", qos: .utility)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

            func finish(_ response: String?) {
                guard gate.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: response)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: payload, completion: .contentProcessed { sendErr in
                        if sendErr != nil {
                            finish(nil)
                            return
                        }
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                            if let data = data, !data.isEmpty {
                                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                                finish(text)
                            } else {
                                finish(nil)
                            }
                        }
                    })
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(nil)
            }
        }
    }

    private struct RTSPResponse {
        let statusCode: Int
        let statusLine: String
        let server: String?
        let publicMethods: String?
        let wwwAuth: String?
        let videoCodec: String?
    }

    private static func sendRTSP(host: String, port: UInt16, method: String, path: String) async -> RTSPResponse? {
        let target = "rtsp://\(host):\(port)\(path)"
        let req = "\(method) \(target) RTSP/1.0\r\nCSeq: 1\r\nAccept: application/sdp\r\nUser-Agent: LaneView/5.2.1\r\n\r\n"
        guard let raw = await exchangeText(host: host, port: port, request: req, timeout: 1.0) else {
            return nil
        }
        let rows = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = rows.first, first.uppercased().hasPrefix("RTSP/") else { return nil }
        let tokens = first.split(separator: " ")
        let code = tokens.count >= 2 ? (Int(tokens[1]) ?? 0) : 0

        func header(_ name: String) -> String? {
            let prefix = name.lowercased() + ":"
            for row in rows where row.lowercased().hasPrefix(prefix) {
                return String(row.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }

        var codec: String?
        for row in rows {
            let upper = row.uppercased()
            if upper.contains("H264") { codec = "H264"; break }
            if upper.contains("H265") || upper.contains("HEVC") { codec = "H265"; break }
            if upper.contains("JPEG") || upper.contains("MJPEG") { codec = "MJPEG"; break }
        }

        return RTSPResponse(
            statusCode: code,
            statusLine: String(first.prefix(80)),
            server: header("Server").map { String($0.prefix(60)) },
            publicMethods: header("Public").map { String($0.prefix(80)) },
            wwwAuth: header("WWW-Authenticate").map { String($0.prefix(80)) },
            videoCodec: codec
        )
    }

    private struct HTTPResponse {
        let statusLine: String
        let server: String?
        let snippet: String
    }

    private static func sendHTTPGet(host: String, port: UInt16, path: String) async -> HTTPResponse? {
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nUser-Agent: LaneView/5.2.1\r\nConnection: close\r\n\r\n"
        guard let raw = await exchangeText(host: host, port: port, request: req, timeout: 0.95) else {
            return nil
        }
        let parts = raw.components(separatedBy: "\r\n\r\n")
        let headerBlock = parts.first ?? raw
        let headerLines = headerBlock.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = headerLines.first, first.uppercased().hasPrefix("HTTP/") else { return nil }

        let server = headerLines.first(where: { $0.lowercased().hasPrefix("server:") })
            .map { String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) }

        let bodyRaw = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : ""
        let compact = bodyRaw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        let clean = String(compact.prefix(160))

        return HTTPResponse(
            statusLine: String(first.prefix(80)),
            server: server.map { String($0.prefix(60)) },
            snippet: clean
        )
    }
}
