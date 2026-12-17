import Foundation
import Combine
import Network
import Darwin

// On-device local-network RTSP auto-discovery and diagnostic log collector for JASSO
// (including JAS-200S+ / Viidure) and similar Wi-Fi dashcams.
// Uses only Apple Network + Darwin SDKs (no extra pods).
// Strictly bounded to Wi-Fi gateway/AP candidates and read-only RTSP/HTTP probes.
//
// IMPORTANT: All NWConnection and GCD network callbacks live inside non-isolated
// RTSPNetProbe (never inside @MainActor RTSPDiscovery) so Swift 6 / iOS 26-27
// dynamic actor isolation checks never trap on background queues.

@MainActor
final class RTSPDiscovery: ObservableObject {
    @Published private(set) var scanning = false
    @Published private(set) var progress = ""
    @Published private(set) var foundURL: URL?
    @Published private(set) var logText = ""
    @Published private(set) var summary = ""

    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
        if scanning {
            scanning = false
            progress = "Đã hủy dò camera"
        }
    }

    func scan(
        preferredInput: String,
        onFound: @escaping (URL) -> Void,
        onFinished: ((URL?) -> Void)? = nil
    ) {
        cancel()
        scanning = true
        foundURL = nil
        summary = ""
        progress = "Đang kiểm tra Wi-Fi cục bộ…"
        logText = ""

        let preferredHost = RTSPNetProbe.extractHost(from: preferredInput)
        task = Task { [weak self] in
            let result = await RTSPNetProbe.runDiscovery(preferredHost: preferredHost) { status in
                Task { @MainActor [weak self] in
                    guard let self, self.scanning else { return }
                    self.progress = status
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.scanning = false
            self.foundURL = result.foundURL
            self.logText = result.log
            self.summary = result.summary
            self.progress = result.summary
            if let url = result.foundURL {
                onFound(url)
            }
            onFinished?(result.foundURL)
        }
    }
}

// MARK: - Non-isolated Network Engine (Safe on Background Queues)

private enum RTSPNetProbe {
    struct DiscoveryResult: Sendable {
        let foundURL: URL?
        let summary: String
        let log: String
    }

    // Single shared utility queue prevents GCD thread/queue explosion.
    private static let netQueue = DispatchQueue(label: "vn.laneview.discovery.net", qos: .utility)

    // Priority ports probed sequentially with generous timeout so embedded lwIP dashcam stacks
    // (small TCP PCB pool) are never flooded by parallel SYNs.
    private static let priorityPorts: [UInt16] = [554, 8080, 80, 8554]
    private static let secondaryPorts: [UInt16] = [8081, 3333, 5000, 9092, 8000, 7878, 8888, 1935]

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
        "/live/video0",
        "/live/video1",
        "/live/stream0",
        "/live/stream1",
        "/live/h264",
        "/live/mjpeg",
        "/livestream/1",
        "/livestream/2",
        "/livestream/0",
        "/livestream/11",
        "/livestream/12",
        "/livestream/13",
        "/livestream/21",
        "/livestream/22",
        "/livestream/main",
        "/livestream/sub",
        "/livestream/front",
        "/livestream/rear",
        "/video/live00_0",
        "/video/live00_1",
        "/video/live0",
        "/video/live1",
        "/video/main",
        "/video/sub",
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
        "/stream/live",
        "/stream/ch0",
        "/stream/ch1",
        "/Streaming/Channels/101",
        "/Streaming/Channels/102",
        // Channel / numeric / codec-file variants
        "/0",
        "/1",
        "/2",
        "/0/0",
        "/0/1",
        "/1/0",
        "/1/1",
        "/11",
        "/12",
        "/101",
        "/102",
        "/ch0",
        "/ch1",
        "/ch00",
        "/ch01",
        "/ch0_0",
        "/ch0_1",
        "/ch00_0",
        "/ch00_1",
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
        "/main_stream",
        "/sub_stream",
        "/av_stream",
        "/av0_0",
        "/av0_1",
        "/av0",
        "/av1",
        "/av4",
        "/video",
        "/video0",
        "/video1",
        "/video2",
        "/videoMain",
        "/videoSub",
        "/video.264",
        "/video.h264",
        "/video.mp4",
        "/video.mjpg",
        "/cam",
        "/cam0",
        "/cam1",
        "/cam/live",
        "/cam/realmonitor",
        "/cam/realmonitor?channel=1&subtype=0",
        "/front",
        "/rear",
        "/dvr",
        "/dvr/live",
        "/MAIN.264",
        "/SUB.264",
        "/play.264",
        "/play0.264",
        "/play1.264",
        "/test.264",
        "/live.264",
        "/live.h264",
        "/stream.h264",
        "/stream.264",
        "/xxx.mov",
        "/xxx.mp4",
        "/movie/live",
        "/movie/front",
        "/movie/rear",
        "/rt_live",
        "/rtsp_live",
        "/rtsp/live",
        "/rtsp/streaming",
        "/rtsp/0",
        "/rtsp/1",
        "/realtime",
        "/webcam",
        "/preview",
        "/liveview",
        "/live_view",
        "/live.sdp",
        "/stream.sdp",
        "/video.sdp",
        "/h264.sdp",
        "/h264_ulaw.sdp",
        "/h264Preview_01_main",
        "/onvif1",
        "/onvif2",
        "/profile1",
        "/media/video1",
        "/media/live/0",
        "/media/live/1",
        "/h264_stream",
        "/ch01/0",
        "/ch00/0",
        "/Preview_01_main",
        "/video_h264",
        "/stream_h264",
        "/live_h264",
        "/rtsp/h264",
        "/media/stream",
        "/front/live",
        "/main/0",
        "/"
    ]

    // Read/live-info HTTP/CGI endpoints used by Viidure, MStar/SigmaStar, Novatek, HiSilicon, Qubo, JieLi.
    private static let httpProbePaths: [String] = [
        "/",
        "/app/getmediainfo",
        "/app/getdeviceattr",
        "/stream/V1_LiveUrl?mobileUuid=laneview&quality=HD",
        "/?custom=1&cmd=3014",
        "/cgi-bin/Config.cgi?action=get&property=Camera.Preview.RTSP.*",
        "/app/enterlive",
        "/app/getdevinfo",
        "/app/getdeviceinfo",
        "/app/getliveurl",
        "/app/getcamchnl",
        "/app/getfilelist",
        "/cgi-bin/Config.cgi?action=get&property=Net.WIFI_AP.SSID",
        "/cgi-bin/hisnet/getdeviceattr.cgi",
        "/cgi-bin/hisnet/getcamchnl.cgi",
        "/?custom=1&cmd=2015",
        "/System/info",
        "/stream/V1_LiveUrl?mobileUuid=laneview&quality=SD",
        "/?action=stream",
        "/DCIM/"
    ]

    static func runDiscovery(
        preferredHost: String?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> DiscoveryResult {
        var lines: [String] = []
        let stamp = ISO8601DateFormatter().string(from: Date())
        lines.append("=== LaneView Deep RTSP Discovery Log ===")
        lines.append("Thời gian: \(stamp)")

        let wifi = wifiIPv4()
        let hasWiFi = wifi != nil
        if let wifi = wifi {
            lines.append("Wi-Fi iPhone (\(wifi.name)): \(wifi.ip) (mask \(wifi.mask))")
        } else {
            lines.append("Wi-Fi iPhone (en0): Không phát hiện IPv4 — kiểm tra đã kết nối Wi-Fi cam JASSO chưa")
        }

        let hosts = candidateHosts(wifi: wifi, preferredHost: preferredHost)
        lines.append("Host kiểm tra: \(hosts.joined(separator: ", "))")

        var discoveredURL: URL?
        var mjpegFallbackURL: URL?
        var authRequiredURL: URL?
        var anyOpenPort = false
        var httpOrControlFound = false
        var useWiFiPin = hasWiFi

        for (hostIdx, host) in hosts.enumerated() {
            if Task.isCancelled { break }
            let isPrimary = (hostIdx == 0)
            onProgress("Đang kiểm tra cổng trên \(host)…")

            var openPorts: [UInt16] = []
            var primaryErrors: [String] = []

            // Probe priority ports sequentially to avoid overwhelming lwIP dashcam TCP stack.
            for port in priorityPorts {
                if Task.isCancelled { break }
                let outcome = await probeTCP(
                    host: host,
                    port: port,
                    timeout: isPrimary ? 1.4 : 0.65,
                    requireWiFi: useWiFiPin
                )
                switch outcome {
                case .open:
                    openPorts.append(port)
                case .closed(let reason):
                    if isPrimary {
                        primaryErrors.append("\(port):\(reason)")
                    }
                }
            }

            // If Wi-Fi pinning failed on all priority ports of the primary host, retry 554/8080
            // once without interface pinning (handles unusual VPN/routing setups).
            if isPrimary && openPorts.isEmpty && useWiFiPin {
                onProgress("Thử lại cổng chính \(host) (chế độ tiêu chuẩn)…")
                for port in [UInt16(554), UInt16(8080)] {
                    if Task.isCancelled { break }
                    let retry = await probeTCP(host: host, port: port, timeout: 1.2, requireWiFi: false)
                    if case .open = retry {
                        openPorts.append(port)
                        useWiFiPin = false
                    }
                }
            }

            // Only scan secondary dashcam control ports on the primary host (or when already found open).
            if isPrimary || !openPorts.isEmpty {
                onProgress("Đang kiểm tra cổng điều khiển \(host)…")
                for port in secondaryPorts {
                    if Task.isCancelled { break }
                    let outcome = await probeTCP(host: host, port: port, timeout: 0.55, requireWiFi: useWiFiPin)
                    if case .open = outcome {
                        openPorts.append(port)
                    }
                }
            }

            if openPorts.isEmpty {
                if isPrimary && !primaryErrors.isEmpty {
                    lines.append("[\(host)] Không có cổng phản hồi (\(primaryErrors.joined(separator: ", ")))")
                } else {
                    lines.append("[\(host)] Không có cổng phản hồi")
                }
                continue
            }

            anyOpenPort = true
            let portList = openPorts.map(String.init).joined(separator: ", ")
            lines.append("[\(host)] Cổng mở: \(portList)\(useWiFiPin ? " (Wi-Fi en0)" : "")")

            // Step 1: Probe HTTP/raw endpoints FIRST on control/web ports (80, 8080, 8000, 8888, 5000)
            // because Viidure/SigmaStar/Qubo/Novatek cameras either return the exact rtsp:// URL or
            // wake live-view mode when queried over HTTP!
            var hintedURLs: [URL] = []
            var hintedPaths: [String] = []
            for port in openPorts where [80, 8080, 8000, 8888, 5000].contains(port) {
                if Task.isCancelled { break }
                httpOrControlFound = true
                onProgress("Đang đọc phản hồi cổng \(host):\(port)…")

                // First check if this port speaks RTSP directly (e.g., Viidure/Generalplus on :8080)
                if let opt = await sendRTSP(host: host, port: port, method: "OPTIONS", path: "/", timeout: 1.0, requireWiFi: useWiFiPin) {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                    if let found = await probeRTSPPaths(host: host, port: port, extraPaths: [], requireWiFi: useWiFiPin, lines: &lines, authURL: &authRequiredURL, onProgress: onProgress) {
                        discoveredURL = found
                        break
                    }
                }

                // Then probe HTTP endpoints & log raw response if non-HTTP or error.
                var gotAnyHTTP = false
                var consecutiveNoHTTP = 0
                for path in httpProbePaths {
                    if Task.isCancelled { break }
                    let rawOutcome = await sendHTTPProbe(host: host, port: port, path: path, requireWiFi: useWiFiPin)
                    switch rawOutcome {
                    case .http(let resp):
                        gotAnyHTTP = true
                        consecutiveNoHTTP = 0
                        let ctNote = resp.contentType.map { " | CT: \($0)" } ?? ""
                        lines.append("  [HTTP :\(port) \(path)] \(resp.statusLine)\(resp.server.map { " | Server: \($0)" } ?? "")\(ctNote)")
                        if let ct = resp.contentType?.lowercased(),
                           (ct.contains("multipart/x-mixed-replace") || ct.contains("video/") || ct.contains("image/jpeg")),
                           resp.statusLine.contains("200"),
                           mjpegFallbackURL == nil,
                           let streamURL = URL(string: "http://\(host):\(port)\(path)") {
                            mjpegFallbackURL = streamURL
                            lines.append("    -> Phát hiện luồng HTTP video/MJPEG: \(streamURL.absoluteString)")
                        }
                        if !resp.snippet.isEmpty {
                            lines.append("    Body: \(resp.snippet)")
                            for extracted in extractRTSPURLs(from: resp.fullBody) {
                                if !hintedURLs.contains(extracted) { hintedURLs.append(extracted) }
                            }
                            for rel in extractRelativeStreamPaths(from: resp.fullBody) {
                                if !hintedPaths.contains(rel) { hintedPaths.append(rel) }
                            }
                        }
                    case .nonHTTP(let preview):
                        lines.append("  [RAW :\(port) \(path)] \(preview)")
                        if !gotAnyHTTP { consecutiveNoHTTP = 99 }
                    case .noResponse(let reason):
                        consecutiveNoHTTP += 1
                        if path == "/" {
                            lines.append("  [HTTP :\(port) /] Không phản hồi HTTP (\(reason))")
                        }
                    }
                    if !gotAnyHTTP && consecutiveNoHTTP >= 4 {
                        break
                    }
                }
                if discoveredURL != nil { break }
            }
            if discoveredURL != nil { break }

            // Log raw banner on known binary dashcam control ports (8081 GPSOCKET, 3333 JieLi CTP, 7878 Ambarella).
            for port in openPorts where [8081, 3333, 7878, 9092].contains(port) {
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
                let banner = await peekBanner(host: host, port: port, timeout: 0.6, requireWiFi: useWiFiPin)
                lines.append("  [PORT :\(port) \(tag)] Mở\(banner.map { " | Banner: \($0)" } ?? "")")
            }

            // Test any full RTSP URLs discovered inside HTTP responses first.
            for hinted in hintedURLs {
                if Task.isCancelled { break }
                guard let hHost = hinted.host else { continue }
                let hPort = UInt16(hinted.port ?? 554)
                let hPath = hinted.path.isEmpty ? "/" : hinted.path + (hinted.query.map { "?\($0)" } ?? "")
                onProgress("Đang thử URL từ API: \(hinted.absoluteString)…")
                if let resp = await sendRTSP(host: hHost, port: hPort, method: "DESCRIBE", path: hPath, timeout: 1.0, requireWiFi: useWiFiPin) {
                    lines.append("  [HINT DESCRIBE \(hinted.absoluteString)] \(resp.statusLine)\(resp.videoCodec.map { " (\($0))" } ?? "")")
                    if resp.statusCode == 200 {
                        discoveredURL = hinted
                        break
                    }
                }
            }
            if discoveredURL != nil { break }

            // Step 2: Deep RTSP probe on 554 / 8554 / 9092 with hinted paths first + full ~150 path catalog.
            for port in openPorts where [554, 8554, 9092].contains(port) {
                if Task.isCancelled { break }
                onProgress("Đang dò RTSP chuyên sâu \(host):\(port)…")
                if let opt = await sendRTSP(host: host, port: port, method: "OPTIONS", path: "/", timeout: 1.1, requireWiFi: useWiFiPin) {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                } else {
                    lines.append("  [RTSP OPTIONS :\(port)] Không phản hồi RTSP")
                }
                if let found = await probeRTSPPaths(host: host, port: port, extraPaths: hintedPaths, requireWiFi: useWiFiPin, lines: &lines, authURL: &authRequiredURL, onProgress: onProgress) {
                    discoveredURL = found
                    break
                }
            }

            // If RTSP didn't return 200 OK but a live HTTP MJPEG/video stream was verified on :8080, use it!
            if discoveredURL == nil, let mjpeg = mjpegFallbackURL {
                discoveredURL = mjpeg
            }

            // Stop after analyzing the real responding dashcam host.
            break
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

    private static func probeRTSPPaths(
        host: String,
        port: UInt16,
        extraPaths: [String],
        requireWiFi: Bool,
        lines: inout [String],
        authURL: inout URL?,
        onProgress: @escaping @Sendable (String) -> Void
    ) async -> URL? {
        var paths = extraPaths
        for p in rtspPaths where !paths.contains(p) {
            paths.append(p)
        }
        var count404 = 0
        var countNoReply = 0
        var consecutiveNoReply = 0
        let total = paths.count

        for (idx, path) in paths.enumerated() {
            if Task.isCancelled { break }
            if idx % 5 == 0 {
                onProgress("Đang thử \(idx + 1)/\(total): :\(port)\(path)")
            }
            let displayURL = "rtsp://\(host):\(port)\(path)"
            guard let resp = await sendRTSP(host: host, port: port, method: "DESCRIBE", path: path, timeout: 0.65, requireWiFi: requireWiFi) else {
                countNoReply += 1
                consecutiveNoReply += 1
                if consecutiveNoReply >= 5 {
                    lines.append("  [RTSP :\(port)] Dừng sớm sau \(idx + 1)/\(total) path do máy chủ ngừng phản hồi")
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
                continue
            }
            consecutiveNoReply = 0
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
                lines.append("  [DESCRIBE :\(port)\(path)] \(resp.statusLine)")
            }
            // Brief 20ms pause keeps tiny dashcam RTSP servers from dropping back-to-back TCP sockets.
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        lines.append("  [RTSP :\(port) tổng kết] Thử \(total) path: \(count404)x 404 Not Found, \(countNoReply)x không phản hồi")
        return nil
    }

    // MARK: - Wi-Fi IPv4 Inspection

    private struct InterfaceInfo: Sendable {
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

    static func extractHost(from input: String) -> String? {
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

    private static func extractRelativeStreamPaths(from text: String) -> [String] {
        // Parse Config.cgi key=value hints (e.g. Camera.Preview.RTSP.av=liveRTSP/av4) or JSON path hints.
        var out: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.lowercased().contains("rtsp"), let eq = line.firstIndex(of: "=") {
                let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"';,"))
                if !val.isEmpty && !val.lowercased().hasPrefix("rtsp://") && val.count <= 64 {
                    let normalized = val.hasPrefix("/") ? val : "/\(val)"
                    if !out.contains(normalized) { out.append(normalized) }
                }
            }
        }
        return out
    }

    // MARK: - Bounded Network Probes (Wi-Fi Pinned & Thread-Safe)

    private static func makeTCPParameters(requireWiFi: Bool) -> NWParameters {
        let params = NWParameters.tcp
        if requireWiFi {
            params.requiredInterfaceType = .wifi
            params.prohibitedInterfaceTypes = [.cellular]
            params.prohibitExpensivePaths = true
        }
        return params
    }

    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var waitingNote: String?

        func recordWaiting(_ note: String) {
            lock.lock()
            waitingNote = note
            lock.unlock()
        }

        func latestWaiting() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return waitingNote
        }

        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private enum TCPProbeOutcome: Sendable {
        case open
        case closed(String)
    }

    private static func probeTCP(host: String, port: UInt16, timeout: TimeInterval, requireWiFi: Bool) async -> TCPProbeOutcome {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .closed("bad_port") }
        return await withCheckedContinuation { cont in
            let gate = OnceGate()
            let params = makeTCPParameters(requireWiFi: requireWiFi)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)

            let finish: @Sendable (TCPProbeOutcome) -> Void = { value in
                guard gate.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: value)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.open)
                case .waiting(let err):
                    gate.recordWaiting(shortError(err))
                case .failed(let err):
                    finish(.closed(shortError(err)))
                case .cancelled:
                    finish(.closed("cancelled"))
                default:
                    break
                }
            }
            conn.start(queue: netQueue)
            netQueue.asyncAfter(deadline: .now() + timeout) {
                if let w = gate.latestWaiting() {
                    finish(.closed("wait:\(w)"))
                } else {
                    finish(.closed("timeout"))
                }
            }
        }
    }

    private static func shortError(_ err: NWError) -> String {
        switch err {
        case .posix(let code):
            return "POSIX(\(code.rawValue))"
        case .dns(let code):
            return "DNS(\(code))"
        case .tls(let code):
            return "TLS(\(code))"
        default:
            return String(err.localizedDescription.prefix(32))
        }
    }

    private enum RawIO: Sendable {
        case data(Data)
        case empty(String)
    }

    private final class RecvBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var chunks = 0

        func append(_ chunk: Data) -> (Data, Int) {
            lock.lock()
            defer { lock.unlock() }
            if data.count < 8192 {
                data.append(chunk.prefix(8192 - data.count))
            }
            chunks += 1
            return (data, chunks)
        }

        func snapshot() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    private static func needsMoreHTTPBody(_ data: Data) -> Bool {
        guard data.count < 8192 else { return false }
        let sep = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: sep) else {
            // Only wait for header completion if it looks like an HTTP response.
            let prefix = String(decoding: data.prefix(5), as: UTF8.self).uppercased()
            return prefix.hasPrefix("HTTP/")
        }
        let headerText = String(decoding: data[..<range.lowerBound], as: UTF8.self).lowercased()
        // Never wait on live video/MJPEG streams — finish immediately once headers arrive.
        if headerText.contains("multipart/x-mixed-replace") || headerText.contains("content-type: video/") || headerText.contains("content-type: image/jpeg") {
            return false
        }
        let bodyCount = data.count - range.upperBound
        return bodyCount == 0
    }

    private static func exchangeRaw(host: String, port: UInt16, request: Data?, timeout: TimeInterval, requireWiFi: Bool, readHTTPBody: Bool = false) async -> RawIO {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return .empty("invalid port") }
        return await withCheckedContinuation { cont in
            let gate = OnceGate()
            let recvBuf = RecvBuffer()
            let params = makeTCPParameters(requireWiFi: requireWiFi)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)

            let finish: @Sendable (RawIO) -> Void = { value in
                guard gate.claim() else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: value)
            }

            func receiveNext() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, err in
                    if let data = data, !data.isEmpty {
                        let (combined, chunks) = recvBuf.append(data)
                        if readHTTPBody && !isComplete && chunks < 3 && needsMoreHTTPBody(combined) {
                            netQueue.asyncAfter(deadline: .now() + 0.35) {
                                let snap = recvBuf.snapshot()
                                if !snap.isEmpty { finish(.data(snap)) }
                            }
                            receiveNext()
                        } else {
                            finish(.data(combined))
                        }
                    } else {
                        let snap = recvBuf.snapshot()
                        if !snap.isEmpty {
                            finish(.data(snap))
                        } else if let err = err {
                            finish(.empty("err: \(shortError(err))"))
                        } else if isComplete {
                            finish(.empty("EOF"))
                        } else {
                            finish(.empty("empty"))
                        }
                    }
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let payload = request {
                        conn.send(content: payload, completion: .contentProcessed { sendErr in
                            if let sendErr = sendErr {
                                finish(.empty("send: \(shortError(sendErr))"))
                                return
                            }
                            receiveNext()
                        })
                    } else {
                        receiveNext()
                    }
                case .waiting(let err):
                    gate.recordWaiting(shortError(err))
                case .failed(let err):
                    finish(.empty("connect: \(shortError(err))"))
                case .cancelled:
                    finish(.empty("cancelled"))
                default:
                    break
                }
            }
            conn.start(queue: netQueue)
            netQueue.asyncAfter(deadline: .now() + timeout) {
                if let w = gate.latestWaiting() {
                    finish(.empty("wait:\(w)"))
                } else {
                    finish(.empty("timeout"))
                }
            }
        }
    }

    private static func peekBanner(host: String, port: UInt16, timeout: TimeInterval, requireWiFi: Bool) async -> String? {
        switch await exchangeRaw(host: host, port: port, request: nil, timeout: timeout, requireWiFi: requireWiFi) {
        case .data(let d):
            return formatRawPreview(d)
        case .empty:
            return nil
        }
    }

    private static func formatRawPreview(_ data: Data) -> String {
        let slice = data.prefix(96)
        guard !slice.isEmpty else { return "empty" }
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

    private struct RTSPResponse: Sendable {
        let statusCode: Int
        let statusLine: String
        let server: String?
        let publicMethods: String?
        let wwwAuth: String?
        let videoCodec: String?
    }

    private static func sendRTSP(host: String, port: UInt16, method: String, path: String, timeout: TimeInterval = 0.85, requireWiFi: Bool) async -> RTSPResponse? {
        let target = "rtsp://\(host):\(port)\(path)"
        let req = "\(method) \(target) RTSP/1.0\r\nCSeq: 1\r\nAccept: application/sdp\r\nUser-Agent: LibVLC/3.0.18\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return nil }
        guard case .data(let data) = await exchangeRaw(host: host, port: port, request: payload, timeout: timeout, requireWiFi: requireWiFi) else {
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

    private struct HTTPResponse: Sendable {
        let statusLine: String
        let server: String?
        let contentType: String?
        let snippet: String
        let fullBody: String
    }

    private enum HTTPProbeOutcome: Sendable {
        case http(HTTPResponse)
        case nonHTTP(String)
        case noResponse(String)
    }

    private static func sendHTTPProbe(host: String, port: UInt16, path: String, requireWiFi: Bool) async -> HTTPProbeOutcome {
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: LibVLC/3.0.18\r\nConnection: close\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return .noResponse("encode") }
        switch await exchangeRaw(host: host, port: port, request: payload, timeout: 1.3, requireWiFi: requireWiFi, readHTTPBody: true) {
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
            let contentType = headerLines.first(where: { $0.lowercased().hasPrefix("content-type:") })
                .map { String($0.dropFirst(13)).trimmingCharacters(in: .whitespaces) }
            let bodyRaw = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : ""
            let compact = bodyRaw
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return .http(HTTPResponse(
                statusLine: String(first.prefix(80)),
                server: server.map { String($0.prefix(60)) },
                contentType: contentType.map { String($0.prefix(60)) },
                snippet: String(compact.prefix(200)),
                fullBody: bodyRaw
            ))
        }
    }
}
