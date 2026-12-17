import Foundation
import Network
import Darwin

// On-device local-network RTSP auto-discovery and diagnostic log collector for JASSO
// (including JAS-200S+ / Viidure) and similar Wi-Fi dashcams.
// Uses only Apple Network + Darwin SDKs (no extra pods).
// Strictly bounded to Wi-Fi gateway/AP candidates and read-only RTSP/HTTP probes.

@MainActor
final class RTSPDiscovery: ObservableObject {
    @Published private(set) var scanning = false
    @Published private(set) var progress = ""
    @Published private(set) var foundURL: URL?
    @Published private(set) var logText = ""
    @Published private(set) var summary = ""

    private var task: Task<Void, Never>?

    // Extended dashcam port list (RTSP, HTTP, JieLi CTP 3333, GP GPSOCKET 8081, Viidure 5000/9092, Ambarella 7878).
    private static let probePorts: [UInt16] = [
        554, 8080, 80, 8554, 8081, 3333, 2222, 5000, 6666, 7878, 8000, 8192, 8888, 9000, 9092, 1935
    ]

    // Comprehensive case-sensitive RTSP path catalog covering SigmaStar/MStar, Allwinner,
    // Sunplus/iCatch, JieLi, Generalplus, HiSilicon, Novatek, LingTong, JianRong, TXW82x & ONVIF.
    private static let rtspPaths: [String] = [
        // Generalplus / Viidure / MStar / SigmaStar
        "/?action=stream",
        "/liveRTSP/av4",
        "/liveRTSP/av0",
        "/liveRTSP/av1",
        "/liveRTSP/av2",
        "/liveRTSP/v1",
        "/liveRTSP/v2",
        "/liveRTSP/v0",
        // Case-sensitive codec paths (Allwinner / Sunplus / iCatch / TXW / JieLi)
        "/H264",
        "/MJPG",
        "/h264",
        "/mjpg",
        "/MJPEG",
        "/mjpeg",
        "/H265",
        "/h265",
        "/MJPG?W=720&H=400&Q=50&BR=5000000",
        "/H264?W=1280&H=720&FPS=30&BR=4000000",
        // Common live / stream variants
        "/live",
        "/live0",
        "/live1",
        "/live2",
        "/live/0",
        "/live/1",
        "/live/2",
        "/live/main",
        "/live/sub",
        "/live/ch0",
        "/live/ch1",
        "/live/ch00_0",
        "/live/ch00_1",
        "/live/ch01_0",
        "/live/av0",
        "/live/av1",
        "/live/av4",
        "/live/front",
        "/live/rear",
        "/livestream/0",
        "/livestream/1",
        "/livestream/2",
        "/livestream/11",
        "/livestream/12",
        "/livestream/13",
        "/livestream/21",
        "/livestream/22",
        "/stream",
        "/stream0",
        "/stream1",
        "/stream2",
        "/stream_0",
        "/stream_1",
        "/stream/0",
        "/stream/1",
        "/stream/main",
        "/stream/sub",
        "/Streaming/Channels/101",
        "/Streaming/Channels/102",
        // Channel / numeric / codec-file variants
        "/0",
        "/1",
        "/2",
        "/0/0",
        "/0/1",
        "/1/1",
        "/11",
        "/12",
        "/ch0",
        "/ch1",
        "/ch00",
        "/ch01",
        "/ch0_0",
        "/ch0_1",
        "/ch0_0.h264",
        "/ch0_1.h264",
        "/ch0_0.264",
        "/ch0_1.264",
        "/ch1_0.264",
        "/main",
        "/sub",
        "/MainStream",
        "/SubStream",
        "/mainstream",
        "/substream",
        "/av_stream",
        "/av0_0",
        "/av0_1",
        "/video",
        "/video0",
        "/video1",
        "/video2",
        "/videoMain",
        "/videoSub",
        "/video.264",
        "/video.h264",
        "/video.mp4",
        "/cam",
        "/cam0",
        "/cam1",
        "/cam/realmonitor",
        "/front",
        "/rear",
        "/MAIN.264",
        "/SUB.264",
        "/play.264",
        "/test.264",
        "/xxx.mov",
        "/xxx.mp4",
        "/movie/live",
        "/rt_live",
        "/rtsp_live",
        "/rtsp/live",
        "/rtsp/streaming",
        "/realtime",
        "/webcam",
        "/preview",
        "/live.sdp",
        "/stream.sdp",
        "/video.sdp",
        "/h264.sdp",
        "/onvif1",
        "/onvif2",
        "/profile1",
        "/media/video1",
        "/"
    ]

    // Read-only HTTP/CGI endpoints used by Viidure, MStar/SigmaStar, Novatek, HiSilicon, Qubo, JieLi.
    private static let httpProbePaths: [String] = [
        "/",
        "/app/getmediainfo",
        "/app/getdevinfo",
        "/app/getdeviceinfo",
        "/cgi-bin/Config.cgi?action=get&property=Camera.Preview.RTSP.*",
        "/cgi-bin/Config.cgi?action=get&property=Net.WIFI_AP.SSID",
        "/cgi-bin/hisnet/getdeviceattr.cgi",
        "/?custom=1&cmd=3014",
        "/System/info",
        "/stream/V1_LiveUrl?mobileUuid=laneview&quality=HD",
        "/?action=stream",
        "/DCIM/"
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
        lines.append("=== LaneView Deep RTSP Discovery Log ===")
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
        var httpOrControlFound = false

        for host in hosts {
            if Task.isCancelled { break }
            progress = "Đang quét 16 cổng trên \(host)…"
            let openPorts = await Self.scanPorts(host: host, ports: Self.probePorts)
            if openPorts.isEmpty {
                lines.append("[\(host)] Không có cổng phản hồi")
                continue
            }
            anyOpenPort = true
            let portList = openPorts.map(String.init).joined(separator: ", ")
            lines.append("[\(host)] Cổng mở: \(portList)")

            // Step 1: Probe HTTP/raw endpoints FIRST on control/web ports (80, 8080, 8000, 8888, 5000)
            // because some Viidure/SigmaStar/Qubo cameras directly return the exact rtsp:// URL!
            var hintedURLs: [URL] = []
            for port in openPorts where [80, 8080, 8000, 8888, 5000, 8192].contains(port) {
                if Task.isCancelled { break }
                httpOrControlFound = true
                progress = "Đang đọc phản hồi cổng \(host):\(port)…"

                // First check if this port speaks RTSP directly (e.g., Viidure/Generalplus on :8080)
                if let opt = await Self.sendRTSP(host: host, port: port, method: "OPTIONS", path: "/") {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                    if let found = await self.probeRTSPPaths(host: host, port: port, extraPaths: [], lines: &lines, authURL: &authRequiredURL) {
                        discoveredURL = found
                        break
                    }
                }

                // Then probe HTTP endpoints & log raw response if non-HTTP or error.
                var gotAnyHTTP = false
                for path in Self.httpProbePaths {
                    if Task.isCancelled { break }
                    let rawOutcome = await Self.sendHTTPProbe(host: host, port: port, path: path)
                    switch rawOutcome {
                    case .http(let resp):
                        gotAnyHTTP = true
                        lines.append("  [HTTP :\(port) \(path)] \(resp.statusLine)\(resp.server.map { " | Server: \($0)" } ?? "")")
                        if !resp.snippet.isEmpty {
                            lines.append("    Body: \(resp.snippet)")
                            for extracted in Self.extractRTSPURLs(from: resp.fullBody) {
                                if !hintedURLs.contains(extracted) { hintedURLs.append(extracted) }
                            }
                        }
                    case .nonHTTP(let preview):
                        if path == "/" {
                            lines.append("  [RAW :\(port) /] \(preview)")
                        }
                    case .noResponse(let reason):
                        if path == "/" {
                            lines.append("  [HTTP :\(port) /] Không phản hồi HTTP (\(reason))")
                        }
                    }
                    // If root timed out with zero data, skip remaining HTTP paths on this port.
                    if path == "/" && !gotAnyHTTP {
                        // Still test one Viidure/MStar endpoint in case root is ignored
                        if case .http(let resp2) = await Self.sendHTTPProbe(host: host, port: port, path: "/app/getmediainfo") {
                            gotAnyHTTP = true
                            lines.append("  [HTTP :\(port) /app/getmediainfo] \(resp2.statusLine)")
                            if !resp2.snippet.isEmpty {
                                lines.append("    Body: \(resp2.snippet)")
                                for extracted in Self.extractRTSPURLs(from: resp2.fullBody) {
                                    if !hintedURLs.contains(extracted) { hintedURLs.append(extracted) }
                                }
                            }
                        } else {
                            break
                        }
                    }
                }
                if discoveredURL != nil { break }
            }
            if discoveredURL != nil { break }

            // Log raw banner on known binary dashcam control ports (8081 GPSOCKET, 3333 JieLi CTP, 7878 Ambarella).
            for port in openPorts where [8081, 3333, 2222, 6666, 7878, 9000, 9092].contains(port) {
                if Task.isCancelled { break }
                httpOrControlFound = true
                let tag: String
                switch port {
                case 8081: tag = "GPSOCKET?"
                case 3333: tag = "JieLi-CTP?"
                case 7878: tag = "Ambarella?"
                case 9092: tag = "Viidure-9092?"
                default: tag = "Control"
                }
                let banner = await Self.peekBanner(host: host, port: port, timeout: 0.5)
                lines.append("  [PORT :\(port) \(tag)] Mở\(banner.map { " | Banner: \($0)" } ?? "")")
            }

            // Test any RTSP URLs discovered inside HTTP responses first.
            for hinted in hintedURLs {
                if Task.isCancelled { break }
                guard let hHost = hinted.host else { continue }
                let hPort = UInt16(hinted.port ?? 554)
                let hPath = hinted.path.isEmpty ? "/" : hinted.path + (hinted.query.map { "?\($0)" } ?? "")
                progress = "Đang thử URL từ API: \(hinted.absoluteString)…"
                if let resp = await Self.sendRTSP(host: hHost, port: hPort, method: "DESCRIBE", path: hPath) {
                    lines.append("  [HINT DESCRIBE \(hinted.absoluteString)] \(resp.statusLine)\(resp.videoCodec.map { " (\($0))" } ?? "")")
                    if resp.statusCode == 200 {
                        discoveredURL = hinted
                        break
                    }
                }
            }
            if discoveredURL != nil { break }

            // Step 2: Deep RTSP probe on 554 / 8554 / 9092 with full ~120 path catalog.
            for port in openPorts where [554, 8554, 9092].contains(port) {
                if Task.isCancelled { break }
                progress = "Đang dò RTSP chuyên sâu \(host):\(port)…"
                if let opt = await Self.sendRTSP(host: host, port: port, method: "OPTIONS", path: "/") {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                } else {
                    lines.append("  [RTSP OPTIONS :\(port)] Không phản hồi RTSP")
                }
                if let found = await self.probeRTSPPaths(host: host, port: port, extraPaths: [], lines: &lines, authURL: &authRequiredURL) {
                    discoveredURL = found
                    break
                }
            }
            if discoveredURL != nil { break }
        }

        let summaryText: String
        if let found = discoveredURL {
            summaryText = "Tìm thấy \(found.absoluteString) — đang tự kết nối"
            lines.append("KẾT QUẢ: THÀNH CÔNG -> \(found.absoluteString)")
        } else if let authURL = authRequiredURL {
            summaryText = "Cam mở RTSP tại \(authURL.absoluteString) nhưng yêu cầu mật khẩu"
            lines.append("KẾT QUẢ: CẦN XÁC THỰC (401) -> \(authURL.absoluteString)")
        } else if httpOrControlFound {
            summaryText = "Đã lấy log cổng điều khiển — sao chép log gửi phân tích"
            lines.append("KẾT QUẢ: CHƯA THẤY PATH RTSP 200 OK (XEM LOG CỔNG ĐIỀU KHIỂN)")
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

    private func probeRTSPPaths(
        host: String,
        port: UInt16,
        extraPaths: [String],
        lines: inout [String],
        authURL: inout URL?
    ) async -> URL? {
        var paths = extraPaths
        for p in Self.rtspPaths where !paths.contains(p) {
            paths.append(p)
        }
        var count404 = 0
        var countNoReply = 0
        let total = paths.count

        for (idx, path) in paths.enumerated() {
            if Task.isCancelled { break }
            if idx % 6 == 0 {
                progress = "Đang thử \(idx + 1)/\(total): :\(port)\(path)"
            }
            let displayURL = "rtsp://\(host):\(port)\(path)"
            guard let resp = await Self.sendRTSP(host: host, port: port, method: "DESCRIBE", path: path, timeout: 0.45) else {
                countNoReply += 1
                // Stop early if server completely stopped answering RTSP
                if countNoReply >= 3 && count404 == 0 {
                    lines.append("  [RTSP :\(port)] Dừng sớm do không phản hồi DESCRIBE")
                    return nil
                }
                continue
            }
            if resp.statusCode == 200 {
                let codecNote = resp.videoCodec.map { " (\($0))" } ?? ""
                lines.append("  [DESCRIBE :\(port)\(path)] \(resp.statusLine)\(codecNote)")
                if let valid = URL(string: displayURL) {
                    return valid
                }
            } else if resp.statusCode == 401 {
                lines.append("  [DESCRIBE :\(port)\(path)] \(resp.statusLine)\(resp.wwwAuth.map { " | \($0)" } ?? "")")
                if authURL == nil { authURL = URL(string: displayURL) }
            } else if resp.statusCode == 404 {
                count404 += 1
            } else {
                // Any unusual status (400, 403, 454, 500, 503) is a huge diagnostic clue — always log it!
                lines.append("  [DESCRIBE :\(port)\(path)] \(resp.statusLine)")
            }
        }
        lines.append("  [RTSP :\(port) tổng kết] Thử \(total) path: \(count404)x 404 Not Found, \(countNoReply)x không phản hồi")
        return nil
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
        for common in ["192.168.1.1", "192.168.1.254", "192.168.169.1", "192.168.100.1", "192.168.0.1", "192.168.42.1"] {
            appendUnique(common)
        }
        return Array(list.prefix(6))
    }

    private static func extractRTSPURLs(from text: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: "rtsp://[^\\s\"'<>\\\\]+", options: .caseInsensitive) else {
            return []
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out: [URL] = []
        for m in matches {
            let s = ns.substring(with: m.range)
            if let u = URL(string: s), !out.contains(u) {
                out.append(u)
            }
        }
        return out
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
                    let ok = await probeTCP(host: host, port: port, timeout: 0.75)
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

    private enum RawIO {
        case data(Data)
        case empty(String)
    }

    private static func exchangeRaw(host: String, port: UInt16, request: Data?, timeout: TimeInterval) async -> RawIO {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .empty("invalid port") }
        return await withCheckedContinuation { cont in
            let gate = OnceGate()
            let queue = DispatchQueue(label: "vn.laneview.discovery.io.\(port)", qos: .utility)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

            func finish(_ value: RawIO) {
                guard gate.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: value)
            }

            func startReceive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, err in
                    if let data = data, !data.isEmpty {
                        finish(.data(data))
                    } else if let err = err {
                        finish(.empty("err: \(err.localizedDescription)"))
                    } else if isComplete {
                        finish(.empty("EOF"))
                    } else {
                        finish(.empty("empty"))
                    }
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let payload = request {
                        conn.send(content: payload, completion: .contentProcessed { sendErr in
                            if let sendErr = sendErr {
                                finish(.empty("send err: \(sendErr.localizedDescription)"))
                                return
                            }
                            startReceive()
                        })
                    } else {
                        startReceive()
                    }
                case .failed(let err):
                    finish(.empty("connect err: \(err.localizedDescription)"))
                case .cancelled:
                    finish(.empty("cancelled"))
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                finish(.empty("timeout"))
            }
        }
    }

    private static func peekBanner(host: String, port: UInt16, timeout: TimeInterval) async -> String? {
        switch await exchangeRaw(host: host, port: port, request: nil, timeout: timeout) {
        case .data(let d):
            return formatRawPreview(d)
        case .empty:
            return nil
        }
    }

    private static func formatRawPreview(_ data: Data) -> String {
        let slice = data.prefix(96)
        let asciiCount = slice.filter { ($0 >= 32 && $0 <= 126) || $0 == 9 || $0 == 10 || $0 == 13 }.count
        if asciiCount * 10 >= slice.count * 7 {
            let text = String(decoding: slice, as: UTF8.self)
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return "\"\(text.prefix(120))\""
        }
        let hex = slice.prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ")
        return "HEX(\(data.count)B): \(hex)"
    }

    private struct RTSPResponse {
        let statusCode: Int
        let statusLine: String
        let server: String?
        let publicMethods: String?
        let wwwAuth: String?
        let videoCodec: String?
    }

    private static func sendRTSP(host: String, port: UInt16, method: String, path: String, timeout: TimeInterval = 0.85) async -> RTSPResponse? {
        let target = "rtsp://\(host):\(port)\(path)"
        let req = "\(method) \(target) RTSP/1.0\r\nCSeq: 1\r\nAccept: application/sdp\r\nUser-Agent: LaneView/5.2.1\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return nil }
        guard case .data(let data) = await exchangeRaw(host: host, port: port, request: payload, timeout: timeout) else {
            return nil
        }
        let raw = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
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
        let fullBody: String
    }

    private enum HTTPProbeOutcome {
        case http(HTTPResponse)
        case nonHTTP(String)
        case noResponse(String)
    }

    private static func sendHTTPProbe(host: String, port: UInt16, path: String) async -> HTTPProbeOutcome {
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: LaneView/5.2.1\r\nConnection: close\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return .noResponse("encode") }
        switch await exchangeRaw(host: host, port: port, request: payload, timeout: 1.5) {
        case .empty(let reason):
            return .noResponse(reason)
        case .data(let data):
            let raw = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let parts = raw.components(separatedBy: "\r\n\r\n")
            let headerBlock = parts.first ?? raw
            let headerLines = headerBlock.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = headerLines.first, first.uppercased().hasPrefix("HTTP/") else {
                return .nonHTTP(formatRawPreview(data))
            }
            let server = headerLines.first(where: { $0.lowercased().hasPrefix("server:") })
                .map { String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            let bodyRaw = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : ""
            let compact = bodyRaw
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return .http(HTTPResponse(
                statusLine: String(first.prefix(80)),
                server: server.map { String($0.prefix(60)) },
                snippet: String(compact.prefix(200)),
                fullBody: bodyRaw
            ))
        }
    }
}
