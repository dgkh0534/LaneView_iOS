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
    private static let bsdQueue = DispatchQueue(label: "vn.laneview.discovery.bsd", qos: .utility, attributes: .concurrent)

    // Priority ports probed sequentially with generous timeout so embedded lwIP dashcam stacks
    // (small TCP PCB pool) are never flooded by parallel SYNs.
    private static let priorityPorts: [UInt16] = [554, 8080, 80, 8554, 8192, 3333, 8081, 7070]
    private static let secondaryPorts: [UInt16] = [
        5000, 9092, 8000, 7878, 8888, 1935, 6666, 8082, 2222,
        2224, 2226, 2228, 3334, 6667, 6668, 7080, 8001, 8008,
        8083, 8086, 8088, 8089, 8090, 8200, 8800, 8899, 9000,
        9001, 9080, 9090, 9091, 9999, 10000, 10554, 1234, 12345,
        5540, 5544, 5554, 5555, 81, 82, 443, 23, 21,
        3000, 4000, 5001, 6000, 7000, 20000, 34567, 37777
    ]
    private static let udpProbePorts: [UInt16] = [
        2222, 2224, 2226, 2228, 3333, 3702, 5000, 6666,
        7070, 8080, 8800, 8888, 9999, 10000, 12345, 50000
    ]

    // Comprehensive case-sensitive RTSP path catalog covering SigmaStar/MStar, Allwinner,
    // Sunplus/iCatch, JieLi, Generalplus, HiSilicon, Novatek, LingTong, JianRong, TXW82x & ONVIF.
    private static let rtspPaths: [String] = [
        // Generalplus / Viidure / Novatek / MStar / SigmaStar
        "/?action=stream",
        "/xxx.mov",
        "/livestream/1",
        "/livestream/2",
        "/livestream/11",
        "/livestream/12",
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
        "/?custom=1&cmd=3001&par=1",
        "/?custom=1&cmd=2001&par=1",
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
        let extraIfs = activeNonWiFiFlags()
        if let wifi = wifi {
            let note = extraIfs.isEmpty ? "" : " | Khác: \(extraIfs.joined(separator: ", "))"
            lines.append("Wi-Fi iPhone (\(wifi.name)): \(wifi.ip) (mask \(wifi.mask))\(note)")
        } else {
            lines.append("Wi-Fi iPhone (en0): Không phát hiện IPv4 — kiểm tra đã kết nối Wi-Fi cam JASSO chưa")
        }

        var hosts = candidateHosts(wifi: wifi, preferredHost: preferredHost)
        lines.append("Host kiểm tra: \(hosts.joined(separator: ", "))")

        var discoveredURL: URL?
        var mjpegFallbackURL: URL?
        var authRequiredURL: URL?
        var anyOpenPort = false
        var httpOrControlFound = false
        var localNetworkBlocked = false
        var aliveButClosedHosts: [String] = []
        let useWiFiPin = hasWiFi
        var useBSDDirect = false
        let bsdIfName = wifi?.name

        func analyzeHost(_ host: String, isSameSubnet: Bool) async -> Bool {
            if Task.isCancelled { return false }
            onProgress("Đang kiểm tra cổng trên \(host)…")

            var openPorts: [UInt16] = []
            var hostErrors: [String] = []
            var hostAliveRefused = false
            var hostDown = false

            // 1) Trigger iOS Local Network check via NWConnection on port 554/80 first for primary host,
            //    then immediately use direct en0 BSD sockets (IP_BOUND_IF) for same-subnet hosts so active
            //    VPN/Tunnel or 4G/5G signaling never stalls local dashcam probes!
            if isSameSubnet && bsdIfName != nil {
                // Lightweight single NWConnection touch on primary host ensures iOS Local Network prompt fires.
                if host == hosts.first {
                    let nwCheck = await probeTCP(host: host, port: 554, timeout: 0.75, requireWiFi: useWiFiPin)
                    switch nwCheck {
                    case .open:
                        openPorts.append(554)
                    case .closed(let reason):
                        if reason.contains("localnet_denied") || reason.contains("PolicyDenied") {
                            localNetworkBlocked = true
                        }
                    }
                }

                if !localNetworkBlocked {
                    useBSDDirect = true
                    onProgress("Quét trực tiếp \(bsdIfName ?? "en0") trên \(host)…")

                    // Quick liveness + priority ports check on en0 (aborts immediately if host is EHOSTDOWN / POSIX 64!)
                    for port in priorityPorts where !openPorts.contains(port) {
                        if Task.isCancelled || localNetworkBlocked { break }
                        let out = await probeTCPDirectBSD(host: host, port: port, timeout: 1.0, interfaceName: bsdIfName)
                        switch out {
                        case .open:
                            openPorts.append(port)
                        case .closed(let reason):
                            hostErrors.append("\(port):\(reason)")
                            if reason.contains("localnet_denied") {
                                localNetworkBlocked = true
                            } else if reason.contains("refused") {
                                hostAliveRefused = true
                            } else if reason.contains("POSIX(64)") || reason.contains("unreach(65)") {
                                hostDown = true
                            }
                        }
                        if hostDown { break }
                    }

                    // If the same-subnet host is ALIVE (not EHOSTDOWN — e.g. real Router 192.168.1.1),
                    // sweep ALL 50+ secondary dashcam TCP ports directly over en0 in small batches of 6!
                    if !hostDown && !localNetworkBlocked {
                        onProgress("Quét 50+ cổng cam chuyên sâu trên \(host)…")
                        var secRefused: [UInt16] = []
                        let batchSize = 6
                        var offset = 0
                        while offset < secondaryPorts.count && !Task.isCancelled && !localNetworkBlocked {
                            let end = min(secondaryPorts.count, offset + batchSize)
                            let batch = Array(secondaryPorts[offset..<end])
                            let results: [(UInt16, TCPProbeOutcome)] = await withTaskGroup(of: (UInt16, TCPProbeOutcome).self) { group in
                                for p in batch {
                                    group.addTask {
                                        let r = await probeTCPDirectBSD(host: host, port: p, timeout: 1.0, interfaceName: bsdIfName)
                                        return (p, r)
                                    }
                                }
                                var collected: [(UInt16, TCPProbeOutcome)] = []
                                for await item in group { collected.append(item) }
                                return collected
                            }
                            for (p, outcome) in results.sorted(by: { $0.0 < $1.0 }) {
                                switch outcome {
                                case .open:
                                    if !openPorts.contains(p) { openPorts.append(p) }
                                case .closed(let reason):
                                    if reason.contains("localnet_denied") {
                                        localNetworkBlocked = true
                                    } else if reason.contains("refused") {
                                        hostAliveRefused = true
                                        secRefused.append(p)
                                    }
                                }
                            }
                            offset = end
                        }
                        if !secRefused.isEmpty {
                            let preview = secRefused.prefix(8).map(String.init).joined(separator: ",")
                            hostErrors.append("refused[\(preview)]")
                        }
                    }
                }
            } else {
                // Non-same-subnet fallback hosts: quick bounded NWConnection check on core ports
                for port in [UInt16(554), UInt16(8080), UInt16(80), UInt16(8554)] {
                    if Task.isCancelled { break }
                    let outcome = await probeTCP(host: host, port: port, timeout: 0.55, requireWiFi: useWiFiPin)
                    if case .open = outcome, !openPorts.contains(port) {
                        openPorts.append(port)
                    }
                }
            }

            // If alive on en0 (not EHOSTDOWN) but ZERO TCP ports opened, probe 16 dashcam UDP ports directly over en0!
            var udpNotes: [String] = []
            if openPorts.isEmpty && isSameSubnet && !hostDown && !localNetworkBlocked, let ifName = bsdIfName {
                onProgress("Đang dò cổng UDP trên \(host)…")
                let udpResults: [(UInt16, String?)] = await withTaskGroup(of: (UInt16, String?).self) { group in
                    for p in udpProbePorts {
                        group.addTask {
                            let note = await probeUDPDirectBSD(host: host, port: p, timeout: 0.45, interfaceName: ifName)
                            return (p, note)
                        }
                    }
                    var out: [(UInt16, String?)] = []
                    for await item in group { out.append(item) }
                    return out
                }
                for (p, note) in udpResults.sorted(by: { $0.0 < $1.0 }) {
                    if let n = note {
                        udpNotes.append("\(p):\(n)")
                    }
                }
            }

            if openPorts.isEmpty {
                if hostAliveRefused && !aliveButClosedHosts.contains(host) {
                    aliveButClosedHosts.append(host)
                }
                if isSameSubnet && !hostErrors.isEmpty {
                    let statusTag = hostDown ? "Không có thiết bị (EHOSTDOWN)" : "Không có cổng TCP mở"
                    lines.append("[\(host)] \(statusTag) (\(hostErrors.joined(separator: ", ")))")
                } else {
                    lines.append("[\(host)] Không có cổng phản hồi")
                }
                if !udpNotes.isEmpty {
                    httpOrControlFound = true
                    lines.append("  [UDP \(host)] Phản hồi: \(udpNotes.joined(separator: " | "))")
                } else if isSameSubnet && !hostDown && !localNetworkBlocked {
                    lines.append("  [UDP \(host)] 16 cổng UDP phổ biến không phản hồi")
                }
                return false
            }

            anyOpenPort = true
            let portList = openPorts.map(String.init).joined(separator: ", ")
            let transportTag = useBSDDirect ? " (trực tiếp \(bsdIfName ?? "en0"))" : (useWiFiPin ? " (Wi-Fi en0)" : "")
            lines.append("[\(host)] Cổng mở: \(portList)\(transportTag)")

            let activeBSDIf: String? = useBSDDirect ? bsdIfName : nil

            // Step 1: Probe HTTP/raw/RTSP endpoints on open web/control/MJPEG ports
            var hintedURLs: [URL] = []
            var hintedPaths: [String] = []
            let knownBinaryPorts: Set<UInt16> = [3333, 8081, 7878, 6666, 2222, 2224, 2226, 2228]
            let knownRTSPPorts: Set<UInt16> = [554, 8554, 7070, 5540, 5544, 10554, 9092]

            for port in openPorts where !knownBinaryPorts.contains(port) && !knownRTSPPorts.contains(port) {
                if Task.isCancelled { break }
                httpOrControlFound = true
                onProgress("Đang đọc phản hồi cổng \(host):\(port)…")

                // First check if this port speaks RTSP directly (e.g., Viidure/Generalplus on :8080)
                if port != 8192,
                   let opt = await sendRTSP(host: host, port: port, method: "OPTIONS", path: "/", timeout: 1.0, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf) {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                    if let found = await probeRTSPPaths(host: host, port: port, extraPaths: [], requireWiFi: useWiFiPin, bsdInterface: activeBSDIf, lines: &lines, authURL: &authRequiredURL, onProgress: onProgress) {
                        discoveredURL = found
                        break
                    }
                }

                var gotAnyHTTP = false
                var consecutiveNoHTTP = 0
                let pathsToTry = port == 8192 ? ["/", "/?action=stream"] : httpProbePaths
                for path in pathsToTry {
                    if Task.isCancelled { break }
                    let rawOutcome = await sendHTTPProbe(host: host, port: port, path: path, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf)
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
            if discoveredURL != nil { return true }

            // Probe known binary dashcam control ports (3333 JieLi CTP, 8081 GPSOCKET, 7878 Ambarella, 6666...)
            for port in openPorts where knownBinaryPorts.contains(port) {
                if Task.isCancelled { break }
                httpOrControlFound = true
                if port == 3333 {
                    let ctpReply = await probeJieLiCTP(host: host, port: port, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf)
                    lines.append("  [PORT :3333 JieLi-CTP] Mở\(ctpReply.map { " | CTP: \($0)" } ?? "")")
                } else {
                    let tag: String
                    switch port {
                    case 8081: tag = "GPSOCKET"
                    case 7878: tag = "Ambarella"
                    case 6666: tag = "JieLi/Hisilicon"
                    default: tag = "Control"
                    }
                    let banner = await peekBanner(host: host, port: port, timeout: 0.7, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf)
                    lines.append("  [PORT :\(port) \(tag)] Mở\(banner.map { " | Banner: \($0)" } ?? "")")
                }
            }

            // Test any full RTSP URLs discovered inside HTTP responses first.
            for hinted in hintedURLs {
                if Task.isCancelled { break }
                guard let hHost = hinted.host else { continue }
                let hPort = UInt16(hinted.port ?? 554)
                let hPath = hinted.path.isEmpty ? "/" : hinted.path + (hinted.query.map { "?\($0)" } ?? "")
                onProgress("Đang thử URL từ API: \(hinted.absoluteString)…")
                if let resp = await sendRTSP(host: hHost, port: hPort, method: "DESCRIBE", path: hPath, timeout: 1.0, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf) {
                    lines.append("  [HINT DESCRIBE \(hinted.absoluteString)] \(resp.statusLine)\(resp.videoCodec.map { " (\($0))" } ?? "")")
                    if resp.statusCode == 200 {
                        discoveredURL = hinted
                        break
                    }
                }
            }
            if discoveredURL != nil { return true }

            // Step 2: Deep RTSP probe on open RTSP ports (554 / 8554 / 7070 / 9092 / 5540 / 5544 / 10554)
            for port in openPorts where knownRTSPPorts.contains(port) {
                if Task.isCancelled { break }
                onProgress("Đang dò RTSP chuyên sâu \(host):\(port)…")
                if let opt = await sendRTSP(host: host, port: port, method: "OPTIONS", path: "/", timeout: 1.1, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf) {
                    lines.append("  [RTSP OPTIONS :\(port)] \(opt.statusLine)\(opt.server.map { " | Server: \($0)" } ?? "")\(opt.publicMethods.map { " | Public: \($0)" } ?? "")")
                } else {
                    lines.append("  [RTSP OPTIONS :\(port)] Không phản hồi RTSP")
                }
                if let found = await probeRTSPPaths(host: host, port: port, extraPaths: hintedPaths, requireWiFi: useWiFiPin, bsdInterface: activeBSDIf, lines: &lines, authURL: &authRequiredURL, onProgress: onProgress) {
                    discoveredURL = found
                    break
                }
            }

            if discoveredURL == nil, let mjpeg = mjpegFallbackURL {
                discoveredURL = mjpeg
            }

            return true
        }

        for (hostIdx, host) in hosts.enumerated() {
            if Task.isCancelled || localNetworkBlocked { break }
            let isSameSubnet = (wifi?.prefix3 != nil && host.hasPrefix("\(wifi!.prefix3!).")) || (hostIdx == 0)
            let responded = await analyzeHost(host, isSameSubnet: isSameSubnet)
            if responded { break }
        }

        // If nothing responded on standard hosts, do a quick bounded sweep of extra common dashcam AP IPs on the active Wi-Fi subnet.
        if !anyOpenPort && !localNetworkBlocked && !Task.isCancelled, let wifi = wifi, let prefix = wifi.prefix3 {
            let extraEndings = ["2", "3", "10", "20", "100", "101", "169", "253"]
            let extraHosts = extraEndings.map { "\(prefix).\($0)" }.filter { $0 != wifi.ip && !hosts.contains($0) }
            if !extraHosts.isEmpty {
                onProgress("Đang rà thêm thiết bị trên dải \(prefix).x…")
                let foundExtra: (host: String?, blocked: Bool) = await withTaskGroup(of: (String, TCPProbeOutcome).self) { group in
                    for eh in extraHosts {
                        group.addTask {
                            for p in [UInt16(80), UInt16(554), UInt16(8080), UInt16(8192)] {
                                if Task.isCancelled { return (eh, .closed("cancelled")) }
                                let out = await probeTCPDirectBSD(host: eh, port: p, timeout: 1.0, interfaceName: wifi.name)
                                switch out {
                                case .open:
                                    return (eh, .open)
                                case .closed(let r):
                                    if r.contains("localnet_denied") || r.contains("refused") {
                                        return (eh, .closed(r))
                                    }
                                }
                            }
                            return (eh, .closed("timeout"))
                        }
                    }
                    var hitHost: String?
                    var blocked = false
                    for await (eh, out) in group {
                        switch out {
                        case .open:
                            if hitHost == nil { hitHost = eh; group.cancelAll() }
                        case .closed(let r):
                            if r.contains("localnet_denied") { blocked = true; group.cancelAll() }
                            else if r.contains("refused") && hitHost == nil { hitHost = eh; group.cancelAll() }
                        }
                    }
                    return (hitHost, blocked)
                }
                if foundExtra.blocked {
                    localNetworkBlocked = true
                } else if let eh = foundExtra.host {
                    useBSDDirect = true
                    hosts.append(eh)
                    lines.append("[Rà subnet] Phát hiện thiết bị hoạt động tại \(eh)")
                    _ = await analyzeHost(eh, isSameSubnet: true)
                }
            }
        }

        if !aliveButClosedHosts.isEmpty {
            lines.append("Host phản hồi mạng (nhưng đóng cổng chuẩn): \(aliveButClosedHosts.joined(separator: ", "))")
        }

        let summaryText: String
        if let found = discoveredURL {
            summaryText = "Tìm thấy \(found.absoluteString) — đang tự kết nối"
            lines.append("KẾT QUẢ: THÀNH CÔNG -> \(found.absoluteString)")
        } else if let authURL = authRequiredURL {
            summaryText = "Cam mở RTSP tại \(authURL.absoluteString) nhưng yêu cầu mật khẩu"
            lines.append("KẾT QUẢ: CẦN XÁC THỰC (401) -> \(authURL.absoluteString)")
        } else if localNetworkBlocked {
            summaryText = "iOS đang chặn quyền Mạng cục bộ · mở Cài đặt → LaneView → bật Mạng cục bộ"
            lines.append("KẾT QUẢ: BỊ CHẶN QUYỀN MẠNG CỤC BỘ (Bật Cài đặt -> Quyền riêng tư -> Mạng cục bộ -> LaneView)")
        } else if httpOrControlFound {
            summaryText = "Đã lấy log cổng điều khiển — sao chép log gửi phân tích"
            lines.append("KẾT QUẢ: CHƯA THẤY PATH RTSP 200 OK (XEM LOG CỔNG ĐIỀU KHIỂN)")
        } else if !anyOpenPort {
            if wifi == nil {
                summaryText = "Chưa kết nối Wi-Fi camera JASSO"
            } else if !aliveButClosedHosts.isEmpty {
                summaryText = "Thấy thiết bị tại \(aliveButClosedHosts[0]) nhưng đóng cổng RTSP/HTTP"
            } else {
                summaryText = "Không thấy cổng camera mở · kiểm tra đúng Wi-Fi JASSO, tắt VPN và bật Mạng cục bộ"
            }
            lines.append("KẾT QUẢ: KHÔNG CÓ CỔNG PHẢN HỒI")
            if let wifi = wifi {
                lines.append("GỢI Ý: Vào Cài đặt Wi-Fi bấm (i) ở Wi-Fi cam JASSO xem mục 'Bộ định tuyến' (IP cam), kiểm tra quyền Mạng cục bộ của LaneView và tắt tạm 4G/VPN nếu cần (en0=\(wifi.ip)).")
            }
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
        bsdInterface: String?,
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
            guard let resp = await sendRTSP(host: host, port: port, method: "DESCRIBE", path: path, timeout: 0.65, requireWiFi: requireWiFi, bsdInterface: bsdInterface) else {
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

    private static func activeNonWiFiFlags() -> [String] {
        var addrList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrList) == 0, let first = addrList else { return [] }
        defer { freeifaddrs(addrList) }

        var hasCellular = false
        var hasVPN = false
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let flags = Int32(current.pointee.ifa_flags)
            let up = (flags & IFF_UP) != 0
            let running = (flags & IFF_RUNNING) != 0
            if up && running,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET),
               let namePtr = current.pointee.ifa_name {
                let name = String(cString: namePtr)
                if name.hasPrefix("pdp_ip") { hasCellular = true }
                if name.hasPrefix("utun") || name.hasPrefix("ipsec") { hasVPN = true }
            }
            cursor = current.pointee.ifa_next
        }
        var out: [String] = []
        if hasCellular { out.append("4G/5G bật") }
        if hasVPN { out.append("VPN/Tunnel") }
        return out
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

    // MARK: - Bounded Network Probes (Wi-Fi Pinned + Direct BSD IP_BOUND_IF Fallback)

    private static func makeTCPParameters(requireWiFi: Bool) -> NWParameters {
        let params = NWParameters.tcp
        if requireWiFi {
            params.requiredInterfaceType = .wifi
            params.prohibitedInterfaceTypes = [.cellular]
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

    private static func posixReason(_ code: Int32) -> String {
        switch code {
        case ECONNREFUSED:
            return "refused(\(code))"
        case EPERM, EACCES:
            return "localnet_denied(\(code))"
        case EHOSTUNREACH:
            return "unreach(\(code))"
        case ENETUNREACH:
            return "net_unreach(\(code))"
        case ENETDOWN:
            return "net_down(\(code))"
        case ETIMEDOUT:
            return "timeout"
        default:
            return "POSIX(\(code))"
        }
    }

    private static func makeTimeval(_ seconds: TimeInterval) -> timeval {
        let clamped = max(0.25, min(5.0, seconds))
        let sec = Int(clamped)
        let usec = Int32((clamped - Double(sec)) * 1_000_000.0)
        return timeval(tv_sec: __darwin_time_t(sec), tv_usec: __darwin_suseconds_t(usec))
    }

    private static func configureBSDSocket(_ fd: Int32, timeout: TimeInterval, interfaceName: String?) {
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var connSec = Int32(max(1, min(4, Int(ceil(timeout)))))
        _ = Darwin.setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &connSec, socklen_t(MemoryLayout<Int32>.size))

        var tv = makeTimeval(timeout)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        if let ifName = interfaceName, !ifName.isEmpty {
            var ifIndex = Darwin.if_nametoindex(ifName)
            if ifIndex != 0 {
                _ = Darwin.setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
            }
        }
    }

    private static func probeTCPDirectBSD(host: String, port: UInt16, timeout: TimeInterval, interfaceName: String?) async -> TCPProbeOutcome {
        await withCheckedContinuation { cont in
            bsdQueue.async {
                let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
                guard fd >= 0 else {
                    cont.resume(returning: .closed("sock(\(errno))"))
                    return
                }
                defer { Darwin.close(fd) }

                configureBSDSocket(fd, timeout: timeout, interfaceName: interfaceName)

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard Darwin.inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
                    cont.resume(returning: .closed("bad_ip"))
                    return
                }

                let rc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if rc == 0 {
                    cont.resume(returning: .open)
                } else {
                    cont.resume(returning: .closed(posixReason(errno)))
                }
            }
        }
    }

    private static func probeUDPDirectBSD(host: String, port: UInt16, timeout: TimeInterval, interfaceName: String) async -> String? {
        await withCheckedContinuation { cont in
            bsdQueue.async {
                let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
                guard fd >= 0 else {
                    cont.resume(returning: nil)
                    return
                }
                defer { Darwin.close(fd) }

                var tv = makeTimeval(timeout)
                _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                var ifIndex = Darwin.if_nametoindex(interfaceName)
                if ifIndex != 0 {
                    _ = Darwin.setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
                }

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard Darwin.inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
                    cont.resume(returning: nil)
                    return
                }

                let rc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard rc == 0 else {
                    cont.resume(returning: nil)
                    return
                }

                // Tiny read-only hello payload (standard 2-byte keepalive/discovery ping).
                let payload = Data([0x01, 0x01, 0x00, 0x00])
                let sent = payload.withUnsafeBytes { rawBuf -> Int in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return Darwin.send(fd, base, payload.count, 0)
                }
                guard sent > 0 else {
                    cont.resume(returning: nil)
                    return
                }

                var buf = [UInt8](repeating: 0, count: 512)
                let n = Darwin.recv(fd, &buf, buf.count, 0)
                if n > 0 {
                    let data = Data(buf[0..<n])
                    cont.resume(returning: "DATA(\(formatRawPreview(data)))")
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func probeJieLiCTP(host: String, port: UInt16, requireWiFi: Bool, bsdInterface: String?) async -> String? {
        // Read-only JieLi CTP APP_ACCESS handshake frame: "CTP:" + topicLen(u16 LE) + "APP_ACCESS" + bodyLen(u32 LE) + JSON
        let topic = Data("APP_ACCESS".utf8)
        let body = Data("{\"op\":\"PUT\",\"param\":{\"type\":\"1\"}}".utf8)
        var frame = Data("CTP:".utf8)
        var tLen = UInt16(topic.count).littleEndian
        withUnsafeBytes(of: &tLen) { frame.append(contentsOf: $0) }
        frame.append(topic)
        var bLen = UInt32(body.count).littleEndian
        withUnsafeBytes(of: &bLen) { frame.append(contentsOf: $0) }
        frame.append(body)

        switch await exchangeRaw(host: host, port: port, request: frame, timeout: 1.1, requireWiFi: requireWiFi, bsdInterface: bsdInterface) {
        case .data(let d):
            return formatRawPreview(d)
        case .empty:
            return nil
        }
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
            return posixReason(code.rawValue)
        case .dns(let code):
            if code == -65570 { return "PolicyDenied" }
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

    private static func exchangeRawDirectBSD(host: String, port: UInt16, request: Data?, timeout: TimeInterval, interfaceName: String, readHTTPBody: Bool) async -> RawIO {
        await withCheckedContinuation { cont in
            bsdQueue.async {
                let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
                guard fd >= 0 else {
                    cont.resume(returning: .empty("sock(\(errno))"))
                    return
                }
                defer { Darwin.close(fd) }

                configureBSDSocket(fd, timeout: timeout, interfaceName: interfaceName)

                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard Darwin.inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
                    cont.resume(returning: .empty("bad_ip"))
                    return
                }

                let rc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if rc != 0 {
                    cont.resume(returning: .empty("connect: \(posixReason(errno))"))
                    return
                }

                if let payload = request, !payload.isEmpty {
                    var sentTotal = 0
                    while sentTotal < payload.count {
                        let wrote = payload.withUnsafeBytes { rawBuf -> Int in
                            guard let base = rawBuf.baseAddress else { return -1 }
                            return Darwin.send(fd, base.advanced(by: sentTotal), payload.count - sentTotal, 0)
                        }
                        if wrote > 0 {
                            sentTotal += wrote
                        } else {
                            cont.resume(returning: .empty("send: \(posixReason(errno))"))
                            return
                        }
                    }
                }

                var result = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                var chunks = 0
                let deadline = Date().addingTimeInterval(timeout)
                while result.count < 8192 && Date() < deadline {
                    if !result.isEmpty {
                        var shortTV = makeTimeval(0.32)
                        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &shortTV, socklen_t(MemoryLayout<timeval>.size))
                    }
                    let n = Darwin.recv(fd, &buf, min(buf.count, 8192 - result.count), 0)
                    if n > 0 {
                        result.append(contentsOf: buf[0..<n])
                        chunks += 1
                        if !readHTTPBody || chunks >= 3 || !needsMoreHTTPBody(result) {
                            break
                        }
                    } else if n == 0 {
                        break
                    } else {
                        let err = errno
                        if result.isEmpty {
                            cont.resume(returning: .empty(err == EAGAIN || err == EWOULDBLOCK || err == ETIMEDOUT ? "timeout" : "recv: \(posixReason(err))"))
                            return
                        }
                        break
                    }
                }

                if !result.isEmpty {
                    cont.resume(returning: .data(result))
                } else {
                    cont.resume(returning: .empty("timeout"))
                }
            }
        }
    }

    private static func exchangeRaw(host: String, port: UInt16, request: Data?, timeout: TimeInterval, requireWiFi: Bool, readHTTPBody: Bool = false, bsdInterface: String? = nil) async -> RawIO {
        if let ifName = bsdInterface, !ifName.isEmpty {
            return await exchangeRawDirectBSD(host: host, port: port, request: request, timeout: timeout, interfaceName: ifName, readHTTPBody: readHTTPBody)
        }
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

    private static func peekBanner(host: String, port: UInt16, timeout: TimeInterval, requireWiFi: Bool, bsdInterface: String? = nil) async -> String? {
        switch await exchangeRaw(host: host, port: port, request: nil, timeout: timeout, requireWiFi: requireWiFi, bsdInterface: bsdInterface) {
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

    private static func sendRTSP(host: String, port: UInt16, method: String, path: String, timeout: TimeInterval = 0.85, requireWiFi: Bool, bsdInterface: String? = nil) async -> RTSPResponse? {
        let target = "rtsp://\(host):\(port)\(path)"
        let req = "\(method) \(target) RTSP/1.0\r\nCSeq: 1\r\nAccept: application/sdp\r\nUser-Agent: LibVLC/3.0.18\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return nil }
        guard case .data(let data) = await exchangeRaw(host: host, port: port, request: payload, timeout: timeout, requireWiFi: requireWiFi, bsdInterface: bsdInterface) else {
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

    private static func sendHTTPProbe(host: String, port: UInt16, path: String, requireWiFi: Bool, bsdInterface: String? = nil) async -> HTTPProbeOutcome {
        let req = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: LibVLC/3.0.18\r\nConnection: close\r\n\r\n"
        guard let payload = req.data(using: .utf8) else { return .noResponse("encode") }
        switch await exchangeRaw(host: host, port: port, request: payload, timeout: 1.3, requireWiFi: requireWiFi, readHTTPBody: true, bsdInterface: bsdInterface) {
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
