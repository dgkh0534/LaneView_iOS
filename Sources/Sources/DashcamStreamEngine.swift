import Foundation
import Network
import Darwin
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics
import UIKit

enum DashcamConnectionState: Equatable {
    case idle
    case scanning(String)
    case connecting(String)
    case streaming(protocolName: String, resolution: String)
    case failed(String)

    var summaryText: String {
        switch self {
        case .idle:
            return "Chưa kết nối"
        case .scanning(let msg):
            return msg
        case .connecting(let msg):
            return msg
        case .streaming(let proto, let res):
            return res.isEmpty ? "Đang nhận hình • \(proto)" : "Đang nhận hình • \(proto) \(res)"
        case .failed(let reason):
            return "Lỗi: \(reason)"
        }
    }

    var isStreaming: Bool {
        if case .streaming = self { return true }
        return false
    }
}

/// Pure-Swift Hardware H.264 Decoder powered by VideoToolbox (no MobileVLCKit, zero snapshot stalls).
private final class H264HardwareDecoder {
    private var sps: Data?
    private var pps: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var session: VTDecompressionSession?
    private let onDecoded: (CVPixelBuffer) -> Void

    init(onDecoded: @escaping (CVPixelBuffer) -> Void) {
        self.onDecoded = onDecoded
    }

    deinit {
        reset()
    }

    func reset() {
        if let s = session {
            VTDecompressionSessionInvalidate(s)
            session = nil
        }
        formatDesc = nil
        sps = nil
        pps = nil
    }

    func setParameterSets(sps newSps: Data, pps newPps: Data) {
        if newSps == sps && newPps == pps && session != nil { return }
        sps = newSps
        pps = newPps
        rebuildSessionIfReady()
    }

    /// Parses an Annex-B byte stream (`00 00 00 01` or `00 00 01`) into NAL units and decodes them.
    func decodeAnnexB(_ data: Data) {
        let bytes = [UInt8](data)
        var nals: [Data] = []
        var i = 0
        var nalStart = -1

        while i + 3 <= bytes.count {
            let is4 = (i + 4 <= bytes.count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1)
            let is3 = (!is4 && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1)
            if is4 || is3 {
                if nalStart >= 0 && i > nalStart {
                    nals.append(Data(bytes[nalStart..<i]))
                }
                i += is4 ? 4 : 3
                nalStart = i
            } else {
                i += 1
            }
        }
        if nalStart >= 0 && nalStart < bytes.count {
            nals.append(Data(bytes[nalStart..<bytes.count]))
        }
        for nal in nals {
            decodeNAL(nal)
        }
    }

    /// Decodes a single raw H.264 NAL unit (without start code).
    func decodeNAL(_ nal: Data) {
        guard let first = nal.first else { return }
        let nalType = first & 0x1F
        switch nalType {
        case 7: // SPS
            sps = nal
            rebuildSessionIfReady()
            return
        case 8: // PPS
            pps = nal
            rebuildSessionIfReady()
            return
        case 1, 5: // Coded slice (non-IDR / IDR)
            break
        default:
            return
        }

        if session == nil {
            rebuildSessionIfReady()
        }
        guard let vtSession = session, let fmtDesc = formatDesc else { return }

        var lenBE = UInt32(nal.count).bigEndian
        var avcc = Data(capacity: 4 + nal.count)
        withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
        avcc.append(nal)

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return }

        let copyStatus = avcc.withUnsafeBytes { rawBuf -> OSStatus in
            guard let ptr = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: ptr, blockBuffer: bb, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avcc.count
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: fmtDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return }

        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        var infoFlags = VTDecodeInfoFlags()
        let handler = onDecoded
        _ = VTDecompressionSessionDecodeFrame(
            vtSession,
            sampleBuffer: sb,
            flags: [],
            infoFlagsOut: &infoFlags,
            outputHandler: { status, _, imageBuffer, _, _ in
                guard status == noErr, let pb = imageBuffer else { return }
                handler(pb)
            }
        )
    }

    private func rebuildSessionIfReady() {
        guard let spsData = sps, let ppsData = pps, !spsData.isEmpty, !ppsData.isEmpty else { return }
        if let old = session {
            VTDecompressionSessionInvalidate(old)
            session = nil
        }
        formatDesc = nil

        var newDesc: CMVideoFormatDescription?
        let status: OSStatus = spsData.withUnsafeBytes { spsRaw in
            ppsData.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let ptrs: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [spsData.count, ppsData.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &newDesc
                )
            }
        }
        guard status == noErr, let desc = newDesc else { return }
        formatDesc = desc

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        var newSession: VTDecompressionSession?
        let vtStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession
        )
        if vtStatus == noErr {
            session = newSession
        }
    }
}

/// Pure-Swift Multi-Protocol Wi-Fi Dashcam Engine for LaneView iOS (v2.9.0).
/// Supports:
/// - Jieli CTP (TCP 3333 handshake: APP_ACCESS -> OPEN_RT_STREAM -> CTP_KEEP_ALIVE) + UDP 2224/2229 20-byte chunk reassembly
/// - Viidure / LingKe / SigmaStar / Novatek HTTP discovery (`/app/getmediainfo`, `cmd=3001`, CGI) + HTTP-MJPEG stream
/// - Pure-Swift RTSP-over-TCP Interleaved client + hardware VideoToolbox H.264 decoder
/// - Built-in parallel port scanner + live timestamped diagnostic report for JASSO JAS-200S+ (`LNKJ_26f360`).
final class DashcamStreamEngine: NSObject, URLSessionDataDelegate {

    static let shared = DashcamStreamEngine()
    static let frameDidUpdateNotification = Notification.Name("LaneViewDashcamFrameDidUpdate")
    static let stateDidChangeNotification = Notification.Name("LaneViewDashcamStateDidChange")

    private let dashcamQueue = DispatchQueue(label: "vn.laneview.dashcam.engine", qos: .userInitiated)
    private let lock = NSLock()
    private var _state: DashcamConnectionState = .idle
    private var _diagnosticLogs: [String] = []
    private var _latestPreviewImage: UIImage?
    private var _isStreaming: Bool = false

    private var runGeneration: Int = 0
    private var activeHost: String = "192.168.1.1"
    private var activeProtocolName: String = ""
    private var activeWinningUrl: String = ""
    private var lastFrameDeliveredAt: CFTimeInterval = 0
    private var lastPreviewPostedAt: CFTimeInterval = 0
    private var totalFramesDecoded: Int = 0
    private var currentResolutionText: String = ""
    private var selfHealReconnectCount: Int = 0
    private var ctpDiscoveredUrls: [String] = []
    private var didRetryDetectedGateway: Bool = false

    // Active transport handles (all managed strictly on dashcamQueue)
    private var activeTcpConnection: NWConnection?
    private var activeUdpListeners: [NWListener] = []
    private var activeUdpConnections: [NWConnection] = []
    private var keepAliveTimer: DispatchSourceTimer?
    private var fallbackTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var ctpReceiveBuffer = Data()

    // Jieli UDP chunk reassembly state
    private struct UdpFrameBuffer {
        var totalLen: Int
        var bytesReceived: Int = 0
        var chunks: [Int: Data] = [:]
        var isH264: Bool = false
        var updatedAt: CFTimeInterval
    }
    private var udpFrames: [UInt32: UdpFrameBuffer] = [:]

    // HTTP-MJPEG streaming state
    private var mjpegSession: URLSession?
    private var mjpegTask: URLSessionDataTask?
    private var mjpegBuffer = Data()

    // RTSP-over-TCP state
    private var rtspReceiveBuffer = Data()
    private var rtspCSeq: Int = 1
    private var rtspSessionId: String?
    private var rtspTrackUrl: String = ""
    private var rtspBaseUrl: String = ""
    private var rtspFuBuffer = Data()
    private var rtspStage: Int = 0
    private var rtspGotSdp: Bool = false
    private var h264Decoder: H264HardwareDecoder?

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private override init() {
        super.init()
        h264Decoder = H264HardwareDecoder { [weak self] pb in
            self?.handleDecodedHardwareFrame(pb)
        }
    }

    var state: DashcamConnectionState {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    var diagnosticLogs: [String] {
        lock.lock(); defer { lock.unlock() }
        return _diagnosticLogs
    }

    var latestPreviewImage: UIImage? {
        lock.lock(); defer { lock.unlock() }
        return _latestPreviewImage
    }

    var isStreaming: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isStreaming
    }

    func clearLogs() {
        lock.lock()
        _diagnosticLogs.removeAll()
        lock.unlock()
        notifyStateChanged()
    }

    func formattedDiagnosticReport() -> String {
        let st = state.summaryText
        let logs = diagnosticLogs.joined(separator: "\n")
        return """
        === LaneView Dashcam Diagnostics (v2.9.2) ===
        Host: \(activeHost)
        Wi-Fi Gateway (en0): \(detectWifiGatewayIp() ?? "unknown")
        Cached: \(AppTheme.dashcamLastWorkingProto) | \(AppTheme.dashcamLastWorkingUrl)
        Status: \(st)
        Frames decoded: \(totalFramesDecoded)
        --- Log ---
        \(logs)
        """
    }

    // MARK: - Strict iOS Wi-Fi Binding & Local Gateway Detection (v2.9.2)
    private func makeWifiTcpParameters() -> NWParameters {
        let p = NWParameters.tcp
        p.requiredInterfaceType = .wifi
        return p
    }

    private func makeWifiUdpParameters() -> NWParameters {
        let p = NWParameters.udp
        p.requiredInterfaceType = .wifi
        p.allowLocalEndpointReuse = true
        return p
    }

    private func makeWifiUrlSessionConfig(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = resourceTimeout
        cfg.allowsCellularAccess = false
        cfg.allowsExpensiveNetworkAccess = false
        cfg.allowsConstrainedNetworkAccess = true
        return cfg
    }

    /// Reads the iPhone's current Wi-Fi (`en0`) IPv4 address and infers the dashcam AP gateway `<a.b.c>.1`.
    func detectWifiGatewayIp() -> String? {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let iface = current.pointee
            if let namePtr = iface.ifa_name,
               String(cString: namePtr) == "en0",
               let addrPtr = iface.ifa_addr,
               addrPtr.pointee.sa_family == UInt8(AF_INET) {
                var addr = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    let parts = ip.split(separator: ".")
                    if parts.count == 4 {
                        return "\(parts[0]).\(parts[1]).\(parts[2]).1"
                    }
                }
            }
            cursor = iface.ifa_next
        }
        return nil
    }

    private static let ctpDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    func startAutoConnect(host: String = AppTheme.dashcamHost, customUrl: String = AppTheme.dashcamCustomUrl) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "192.168.1.1" : host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCustom = customUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        dashcamQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopInternal(setIdle: false)
            self.runGeneration &+= 1
            let gen = self.runGeneration
            self.activeHost = cleanHost
            self.activeWinningUrl = ""
            self.totalFramesDecoded = 0
            self.lastFrameDeliveredAt = 0
            self.currentResolutionText = ""
            self.selfHealReconnectCount = 0
            self.didRetryDetectedGateway = false
            self.ctpDiscoveredUrls.removeAll()

            let gw = self.detectWifiGatewayIp()
            self.appendLog("Bắt đầu tự dò Camera tại \(cleanHost) (Gateway Wi-Fi en0: \(gw ?? "không rõ"))...")
            self.updateState(.scanning("Đang quét cổng \(cleanHost)…"))

            if !cleanCustom.isEmpty {
                self.appendLog("Thử URL tùy chỉnh: \(cleanCustom)")
                self.tryCustomUrl(cleanCustom, gen: gen) { [weak self] ok in
                    guard let self = self, gen == self.runGeneration else { return }
                    if !ok {
                        self.appendLog("URL tùy chỉnh không phản hồi, chuyển sang tự dò đa giao thức.")
                        self.runAutoDiscoveryPipeline(host: cleanHost, gen: gen)
                    }
                }
            } else {
                // Fast-path: retry last known working protocol/URL for this host first (<1s reconnect!)
                let cachedProto = AppTheme.dashcamLastWorkingProto
                let cachedUrl = AppTheme.dashcamLastWorkingUrl
                if !cachedProto.isEmpty && !cachedUrl.isEmpty && cachedUrl.contains(cleanHost) {
                    self.appendLog("Thử nhanh cấu hình đã lưu: \(cachedProto) → \(cachedUrl)")
                    let fallback: () -> Void = { [weak self] in
                        guard let self = self, gen == self.runGeneration else { return }
                        self.appendLog("Cấu hình cũ không phản hồi, quét lại toàn bộ giao thức...")
                        self.runAutoDiscoveryPipeline(host: cleanHost, gen: gen)
                    }
                    if cachedProto == "Jieli CTP" {
                        self.connectJieliCTP(host: cleanHost, port: 3333, gen: gen) { ok in
                            if !ok { fallback() }
                        }
                    } else if cachedProto == "HTTP-MJPEG" {
                        self.tryHttpMjpegUrlList([cachedUrl], gen: gen) { ok in
                            if !ok { fallback() }
                        }
                    } else if cachedProto == "RTSP/TCP" {
                        self.tryRtspUrlList([cachedUrl], gen: gen) { ok in
                            if !ok { fallback() }
                        }
                    } else {
                        self.runAutoDiscoveryPipeline(host: cleanHost, gen: gen)
                    }
                } else {
                    self.runAutoDiscoveryPipeline(host: cleanHost, gen: gen)
                }
            }
        }
    }

    func runDiagnosticScanOnly(host: String) {
        startAutoConnect(host: host, customUrl: "")
    }

    func stop() {
        dashcamQueue.async { [weak self] in
            self?.stopInternal(setIdle: true)
        }
    }

    private func stopInternal(setIdle: Bool) {
        runGeneration &+= 1
        keepAliveTimer?.cancel()
        keepAliveTimer = nil
        fallbackTimer?.cancel()
        fallbackTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil

        activeTcpConnection?.cancel()
        activeTcpConnection = nil

        for l in activeUdpListeners { l.cancel() }
        activeUdpListeners.removeAll()
        for c in activeUdpConnections { c.cancel() }
        activeUdpConnections.removeAll()

        mjpegTask?.cancel()
        mjpegTask = nil
        mjpegSession?.invalidateAndCancel()
        mjpegSession = nil
        mjpegBuffer.removeAll()

        ctpReceiveBuffer.removeAll()
        rtspReceiveBuffer.removeAll()
        rtspFuBuffer.removeAll()
        udpFrames.removeAll()
        h264Decoder?.reset()

        lock.lock()
        _isStreaming = false
        if setIdle {
            _latestPreviewImage = nil
            _state = .idle
        }
        lock.unlock()

        if setIdle {
            notifyStateChanged()
            TelemetryStore.shared.update {
                $0.isDashcamFeedActive = false
                $0.dashcamProtocolLabel = nil
            }
        }
    }

    private func updateState(_ newState: DashcamConnectionState) {
        let streamingNow = newState.isStreaming
        let protoLabel: String?
        if case .streaming(let p, let r) = newState {
            protoLabel = r.isEmpty ? p : "\(p) • \(r)"
        } else {
            protoLabel = nil
        }
        lock.lock()
        _state = newState
        _isStreaming = streamingNow
        lock.unlock()
        notifyStateChanged()

        if streamingNow || protoLabel != nil {
            TelemetryStore.shared.update {
                $0.dashcamProtocolLabel = protoLabel
                if let p = protoLabel, $0.aiCameraActive {
                    $0.aiStatusText = "Dashcam: \(p)"
                }
            }
        }
    }

    private func notifyStateChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: DashcamStreamEngine.stateDidChangeNotification, object: nil)
        }
    }

    private func appendLog(_ line: String) {
        let ts = DashcamStreamEngine.logTimeFormatter.string(from: Date())
        let entry = "[\(ts)] \(line)"
        lock.lock()
        _diagnosticLogs.append(entry)
        if _diagnosticLogs.count > 120 {
            _diagnosticLogs.removeFirst(_diagnosticLogs.count - 120)
        }
        lock.unlock()
        notifyStateChanged()
    }

    // MARK: - Component A: Fast Parallel Local Port Scanner
    private func scanOpenPorts(host: String, ports: [UInt16], timeout: TimeInterval = 1.4, completion: @escaping ([UInt16]) -> Void) {
        let group = DispatchGroup()
        let resultLock = NSLock()
        var openPorts: [UInt16] = []

        for port in ports {
            group.enter()
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                group.leave()
                continue
            }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: makeWifiTcpParameters())
            var finished = false
            let finish: (Bool, String?) -> Void = { isOpen, reason in
                resultLock.lock()
                if finished {
                    resultLock.unlock()
                    return
                }
                finished = true
                if isOpen { openPorts.append(port) }
                resultLock.unlock()
                conn.cancel()
                if isOpen {
                    self.appendLog("  • Port \(port): MỞ")
                } else if let r = reason {
                    self.appendLog("  • Port \(port): đóng (\(r))")
                }
                group.leave()
            }

            conn.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    finish(true, nil)
                case .failed(let err):
                    finish(false, err.localizedDescription)
                case .cancelled:
                    finish(false, nil)
                default:
                    break
                }
            }
            conn.start(queue: dashcamQueue)

            dashcamQueue.asyncAfter(deadline: .now() + timeout) {
                finish(false, "timeout")
            }
        }

        group.notify(queue: dashcamQueue) {
            completion(openPorts.sorted())
        }
    }

    // MARK: - Auto Discovery Pipeline (Port Scan -> HTTP Activate + Re-Scan -> Jieli CTP -> MJPEG -> RTSP)
    private func runAutoDiscoveryPipeline(host: String, gen: Int) {
        let probePorts: [UInt16] = [80, 554, 2224, 3333, 5000, 6666, 7878, 8080, 8192, 8554]
        scanOpenPorts(host: host, ports: probePorts) { [weak self] openPorts in
            guard let self = self, gen == self.runGeneration else { return }
            if openPorts.isEmpty {
                if !self.didRetryDetectedGateway, let gw = self.detectWifiGatewayIp(), gw != host {
                    self.didRetryDetectedGateway = true
                    self.activeHost = gw
                    self.appendLog("Không thấy cổng mở ở \(host) — tự động chuyển sang Gateway Wi-Fi en0: \(gw)")
                    self.updateState(.scanning("Đang tự dò Gateway \(gw)…"))
                    self.runAutoDiscoveryPipeline(host: gw, gen: gen)
                    return
                }
                self.appendLog("Không phát hiện cổng mở tại \(host). Kiểm tra đã nối Wi-Fi LNKJ_... và bật quyền Mạng cục bộ.")
                self.updateState(.failed("Không tìm thấy camera tại \(host)"))
                return
            }
            self.appendLog("Các cổng đang mở: \(openPorts.map(String.init).joined(separator: ", "))")

            let proceedAfterHttp: ([String], [UInt16]) -> Void = { discoveredUrls, mergedPorts in
                guard gen == self.runGeneration else { return }
                let allUrls = Array(Set(discoveredUrls + self.ctpDiscoveredUrls))

                if mergedPorts.contains(3333) {
                    self.appendLog("Thử giao thức Jieli CTP (TCP 3333 + UDP 2224/2226/2228/2229/6666)...")
                    self.connectJieliCTP(host: host, port: 3333, gen: gen) { [weak self] ok in
                        guard let self = self, gen == self.runGeneration else { return }
                        if !ok {
                            self.appendLog("Jieli CTP chưa có hình, chuyển sang thử HTTP-MJPEG & RTSP...")
                            let combined = Array(Set(allUrls + self.ctpDiscoveredUrls))
                            self.tryMjpegThenRtsp(host: host, openPorts: mergedPorts, discoveredUrls: combined, gen: gen)
                        }
                    }
                } else {
                    self.tryMjpegThenRtsp(host: host, openPorts: mergedPorts, discoveredUrls: allUrls, gen: gen)
                }
            }

            let hasHttp = openPorts.contains(80) || openPorts.contains(8080)
            if hasHttp {
                self.updateState(.scanning("Đang kích hoạt API Viidure/HiSnet/Novatek…"))
                self.probeHttpDiscoveryEndpoints(host: host, openPorts: openPorts, gen: gen) { [weak self] discoveredUrls in
                    guard let self = self, gen == self.runGeneration else { return }
                    // Post-activation re-scan catches on-demand RTSP/MJPEG ports (554/5000/8192/8554)
                    self.appendLog("Quét lại cổng video sau khi gửi lệnh kích hoạt...")
                    self.scanOpenPorts(host: host, ports: [554, 5000, 8192, 8554], timeout: 1.0) { [weak self] newlyOpen in
                        guard let self = self, gen == self.runGeneration else { return }
                        let merged = Array(Set(openPorts + newlyOpen)).sorted()
                        if merged.count > openPorts.count {
                            self.appendLog("Phát hiện cổng mới mở sau kích hoạt: \(merged.map(String.init).joined(separator: ", "))")
                        }
                        proceedAfterHttp(discoveredUrls, merged)
                    }
                }
            } else {
                proceedAfterHttp([], openPorts)
            }
        }
    }

    private func tryCustomUrl(_ urlStr: String, gen: Int, completion: @escaping (Bool) -> Void) {
        let lower = urlStr.lowercased()
        if lower.hasPrefix("rtsp://") {
            tryRtspUrlList([urlStr], gen: gen, completion: completion)
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            tryHttpMjpegUrlList([urlStr], gen: gen, completion: completion)
        } else {
            appendLog("URL không hợp lệ (chỉ hỗ trợ rtsp:// hoặc http://).")
            completion(false)
        }
    }

    private func tryMjpegThenRtsp(host: String, openPorts: [UInt16], discoveredUrls: [String], gen: Int) {
        var httpCandidates: [String] = discoveredUrls.filter { $0.lowercased().hasPrefix("http://") }
        if openPorts.contains(8192) {
            httpCandidates.append("http://\(host):8192/")
        }
        if openPorts.contains(8080) {
            httpCandidates.append("http://\(host):8080/?action=stream")
            httpCandidates.append("http://\(host):8080/live")
            httpCandidates.append("http://\(host):8080/stream")
        }
        if openPorts.contains(80) {
            httpCandidates.append("http://\(host)/live.mjpeg")
            httpCandidates.append("http://\(host)/live")
            httpCandidates.append("http://\(host)/stream")
            httpCandidates.append("http://\(host)/video")
        }

        var rtspCandidates: [String] = discoveredUrls.filter { $0.lowercased().hasPrefix("rtsp://") }
        let rtspPorts = openPorts.filter { [554, 5000, 8554, 8080].contains($0) }
        let paths = ["/livestream/11", "/livestream/12", "/livestream/1", "/live", "/stream", "/", "/live/ch0", "/live/av0", "/xxx.mov", "/ch0_0", "/ch0_0.h264", "/h264", "/video1"]
        for p in rtspPorts {
            for path in paths {
                rtspCandidates.append("rtsp://\(host):\(p)\(path)")
            }
        }

        let startRtsp: () -> Void = { [weak self] in
            guard let self = self, gen == self.runGeneration else { return }
            if rtspCandidates.isEmpty {
                self.appendLog("Không tìm thấy endpoint MJPEG/RTSP phù hợp. Hãy bấm 'Sao chép Log chẩn đoán' để phân tích thêm.")
                self.updateState(.failed("Chưa khớp giao thức (xem log)"))
                return
            }
            self.tryRtspUrlList(rtspCandidates, gen: gen) { [weak self] ok in
                guard let self = self, gen == self.runGeneration else { return }
                if !ok {
                    self.appendLog("Tất cả đường dẫn RTSP đều không trả video. Vui lòng sao chép Log chẩn đoán.")
                    self.updateState(.failed("Không có luồng video (xem log)"))
                }
            }
        }

        if !httpCandidates.isEmpty {
            tryHttpMjpegUrlList(httpCandidates, gen: gen) { [weak self] ok in
                guard let self = self, gen == self.runGeneration else { return }
                if !ok {
                    startRtsp()
                }
            }
        } else {
            startRtsp()
        }
    }

    // MARK: - Component B: Jieli CTP Protocol (TCP 3333 + UDP 2224/2229)
    static func makeCtpPacket(topic: String, json: String) -> Data {
        let topicBytes = Array(topic.utf8)
        let jsonBytes = Array(json.utf8)
        var data = Data(capacity: 4 + 2 + topicBytes.count + 4 + jsonBytes.count)
        data.append(contentsOf: Array("CTP:".utf8))
        var tLen = UInt16(topicBytes.count).littleEndian
        withUnsafeBytes(of: &tLen) { data.append(contentsOf: $0) }
        data.append(contentsOf: topicBytes)
        var jLen = UInt32(jsonBytes.count).littleEndian
        withUnsafeBytes(of: &jLen) { data.append(contentsOf: $0) }
        data.append(contentsOf: jsonBytes)
        return data
    }

    private func connectJieliCTP(host: String, port: UInt16, gen: Int, onResult: @escaping (Bool) -> Void) {
        updateState(.connecting("Đang bắt tay Jieli CTP :\(port)…"))
        activeProtocolName = "Jieli CTP"
        activeWinningUrl = "ctp://\(host):\(port)"
        ctpReceiveBuffer.removeAll()
        udpFrames.removeAll()

        // Listen on all 5 standard Jieli UDP video ports BEFORE sending OPEN_RT_STREAM
        startJieliUdpListeners(ports: [2224, 2226, 2228, 2229, 6666], gen: gen)

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onResult(false)
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: makeWifiTcpParameters())
        activeTcpConnection = conn
        var resolved = false
        let finishFail: (String) -> Void = { [weak self] msg in
            guard let self = self, gen == self.runGeneration, !resolved else { return }
            resolved = true
            self.appendLog("Jieli CTP lỗi: \(msg)")
            self.fallbackTimer?.cancel()
            self.fallbackTimer = nil
            self.keepAliveTimer?.cancel()
            self.keepAliveTimer = nil
            conn.cancel()
            if self.activeTcpConnection === conn { self.activeTcpConnection = nil }
            onResult(false)
        }

        conn.stateUpdateHandler = { [weak self] st in
            guard let self = self, gen == self.runGeneration else { return }
            switch st {
            case .ready:
                let nowStamp = DashcamStreamEngine.ctpDateFormatter.string(from: Date())
                self.appendLog("TCP \(host):\(port) đã kết nối (Wi-Fi) — gửi APP_ACCESS + DATE_TIME + VIDEO_PARAM...")
                self.sendCtp(topic: "APP_ACCESS", json: "{\"op\":\"PUT\",\"param\":{\"ver\":\"25\",\"type\":\"0\"}}", over: conn)
                self.sendCtp(topic: "DATE_TIME", json: "{\"op\":\"PUT\",\"param\":{\"date\":\"\(nowStamp)\"}}", over: conn)
                self.sendCtp(topic: "VIDEO_PARAM", json: "{\"op\":\"GET\"}", over: conn)
                self.receiveCtpLoop(on: conn, gen: gen)

                self.dashcamQueue.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn else { return }
                    self.appendLog("Gửi OPEN_RT_STREAM (1280x720 MJPEG string params)...")
                    self.sendCtp(topic: "OPEN_RT_STREAM", json: "{\"op\":\"PUT\",\"param\":{\"format\":\"0\",\"w\":\"1280\",\"h\":\"720\",\"fps\":\"25\"}}", over: conn)
                }

                // Fallback variant 1: integer JSON params
                self.dashcamQueue.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn, self.totalFramesDecoded == 0 else { return }
                    self.appendLog("Thử OPEN_RT_STREAM (int params)...")
                    self.sendCtp(topic: "OPEN_RT_STREAM", json: "{\"op\":\"PUT\",\"param\":{\"format\":0,\"w\":1280,\"h\":720,\"fps\":25}}", over: conn)
                }

                // Fallback variant 2: H.264 / format 1
                self.dashcamQueue.asyncAfter(deadline: .now() + 4.4) { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn, self.totalFramesDecoded == 0 else { return }
                    self.appendLog("Thử OPEN_RT_STREAM biến thể format=1 (H.264)...")
                    self.sendCtp(topic: "OPEN_RT_STREAM", json: "{\"op\":\"PUT\",\"param\":{\"format\":\"1\",\"w\":\"1280\",\"h\":\"720\",\"fps\":\"25\"}}", over: conn)
                }

                // Fallback variant 3: VGA 640x480
                self.dashcamQueue.asyncAfter(deadline: .now() + 6.4) { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn, self.totalFramesDecoded == 0 else { return }
                    self.appendLog("Thử OPEN_RT_STREAM biến thể 640x480...")
                    self.sendCtp(topic: "OPEN_RT_STREAM", json: "{\"op\":\"PUT\",\"param\":{\"format\":\"0\",\"w\":\"640\",\"h\":\"480\",\"fps\":\"20\"}}", over: conn)
                }

                // Start CTP keep-alive timer every 7.5s
                let ka = DispatchSource.makeTimerSource(queue: self.dashcamQueue)
                ka.schedule(deadline: .now() + 7.5, repeating: 7.5)
                ka.setEventHandler { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn else { return }
                    self.sendCtp(topic: "CTP_KEEP_ALIVE", json: "{\"op\":\"PUT\"}", over: conn)
                }
                ka.resume()
                self.keepAliveTimer = ka

                // Timeout if zero UDP frames decoded within 9.0s
                let ft = DispatchSource.makeTimerSource(queue: self.dashcamQueue)
                ft.schedule(deadline: .now() + 9.0)
                ft.setEventHandler { [weak self] in
                    guard let self = self, gen == self.runGeneration else { return }
                    if self.totalFramesDecoded == 0 {
                        finishFail("Không nhận được khung hình UDP sau 9.0s")
                    } else if !resolved {
                        resolved = true
                        onResult(true)
                    }
                }
                ft.resume()
                self.fallbackTimer = ft

            case .failed(let err):
                finishFail(err.localizedDescription)
            default:
                break
            }
        }
        conn.start(queue: dashcamQueue)
    }

    private func sendCtp(topic: String, json: String, over conn: NWConnection) {
        let pkt = DashcamStreamEngine.makeCtpPacket(topic: topic, json: json)
        conn.send(content: pkt, completion: .contentProcessed { _ in })
    }

    private func receiveCtpLoop(on conn: NWConnection, gen: Int) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self = self, gen == self.runGeneration else { return }
            if let d = data, !d.isEmpty {
                self.ctpReceiveBuffer.append(d)
                self.drainCtpBuffer()
            }
            if error == nil && !isComplete && self.activeTcpConnection === conn {
                self.receiveCtpLoop(on: conn, gen: gen)
            }
        }
    }

    private func drainCtpBuffer() {
        let magic = Data("CTP:".utf8)
        while ctpReceiveBuffer.count >= 10 {
            guard let range = ctpReceiveBuffer.range(of: magic) else {
                ctpReceiveBuffer.removeAll()
                return
            }
            if range.lowerBound > ctpReceiveBuffer.startIndex {
                ctpReceiveBuffer.removeSubrange(ctpReceiveBuffer.startIndex..<range.lowerBound)
            }
            guard ctpReceiveBuffer.count >= 6 else { return }
            let base = ctpReceiveBuffer.startIndex
            let topicLen = Int(ctpReceiveBuffer[base + 4]) | (Int(ctpReceiveBuffer[base + 5]) << 8)
            guard topicLen >= 0 && topicLen < 256 else {
                ctpReceiveBuffer.removeFirst(4)
                continue
            }
            guard ctpReceiveBuffer.count >= 6 + topicLen + 4 else { return }
            let topicData = ctpReceiveBuffer[(base + 6)..<(base + 6 + topicLen)]
            let jOff = base + 6 + topicLen
            let jsonLen = Int(ctpReceiveBuffer[jOff])
                | (Int(ctpReceiveBuffer[jOff + 1]) << 8)
                | (Int(ctpReceiveBuffer[jOff + 2]) << 16)
                | (Int(ctpReceiveBuffer[jOff + 3]) << 24)
            guard jsonLen >= 0 && jsonLen < 65536 else {
                ctpReceiveBuffer.removeFirst(4)
                continue
            }
            let totalSize = 6 + topicLen + 4 + jsonLen
            guard ctpReceiveBuffer.count >= totalSize else { return }
            let jsonData = ctpReceiveBuffer[(jOff + 4)..<(jOff + 4 + jsonLen)]
            let topic = String(data: topicData, encoding: .utf8) ?? "?"
            let jsonStr = String(data: jsonData, encoding: .utf8) ?? ""
            let shortJson = jsonStr.count > 160 ? String(jsonStr.prefix(160)) + "…" : jsonStr
            if topic != "CTP_KEEP_ALIVE" {
                appendLog("CTP ⇐ \(topic): \(shortJson)")
                let embedded = extractStreamUrlsFromHttpBody(jsonStr, host: activeHost)
                for u in embedded where !ctpDiscoveredUrls.contains(u) {
                    ctpDiscoveredUrls.append(u)
                    appendLog("CTP phát hiện URL stream: \(u)")
                }
            }
            ctpReceiveBuffer.removeSubrange(ctpReceiveBuffer.startIndex..<(base + totalSize))
        }
    }

    private func startJieliUdpListeners(ports: [UInt16], gen: Int) {
        for p in ports {
            guard let nwPort = NWEndpoint.Port(rawValue: p) else { continue }
            let params = makeWifiUdpParameters()
            guard let listener = try? NWListener(using: params, on: nwPort) else {
                appendLog("Không mở được UDP listener :\(p)")
                continue
            }
            listener.newConnectionHandler = { [weak self] udpConn in
                guard let self = self, gen == self.runGeneration else {
                    udpConn.cancel()
                    return
                }
                self.activeUdpConnections.append(udpConn)
                udpConn.start(queue: self.dashcamQueue)
                self.receiveUdpDatagram(on: udpConn, gen: gen)
            }
            listener.stateUpdateHandler = { [weak self] st in
                if case .ready = st {
                    self?.appendLog("UDP listener :\(p) sẵn sàng nhận video")
                }
            }
            listener.start(queue: dashcamQueue)
            activeUdpListeners.append(listener)
        }
    }

    private func receiveUdpDatagram(on conn: NWConnection, gen: Int) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self, gen == self.runGeneration else { return }
            if let d = data, !d.isEmpty {
                self.handleJieliUdpPacket(d)
            }
            if error == nil {
                self.receiveUdpDatagram(on: conn, gen: gen)
            }
        }
    }

    private func handleJieliUdpPacket(_ packet: Data) {
        guard packet.count >= 4 else { return }
        let bytes = [UInt8](packet)

        // Fallback 1: raw JPEG packet directly inside UDP
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && packet.count > 200 {
            decodeJpegAndDeliver(packet)
            return
        }
        // Fallback 2: raw H.264 Annex-B directly inside UDP
        if packet.count >= 5 && bytes[0] == 0 && bytes[1] == 0 && (bytes[2] == 1 || (bytes[2] == 0 && bytes[3] == 1)) {
            h264Decoder?.decodeAnnexB(packet)
            return
        }
        // Fallback 3: standard RTP v2 H.264 packet (payload type 96..127) over UDP
        if packet.count > 12 && (bytes[0] & 0xC0) == 0x80 {
            let pt = bytes[1] & 0x7F
            if pt >= 96 {
                parseRtpPayload(packet)
                return
            }
        }

        // Standard Jieli 20-byte LE chunk header (supports multiple back-to-back chunks per datagram)
        let now = CACurrentMediaTime()
        var offset = 0
        while offset + 20 <= bytes.count {
            let chunkType = bytes[offset]
            let isLast = (chunkType & 0x80) != 0
            let isH264 = ((chunkType & 0x0F) == 0x03)
            let payloadLen = Int(readU16LE(bytes, offset + 2))
            let frameSeq = readU32LE(bytes, offset + 4)
            let totalLen = Int(readU32LE(bytes, offset + 8))
            let chunkOff = Int(readU32LE(bytes, offset + 12))

            guard payloadLen > 0 && offset + 20 + payloadLen <= bytes.count && totalLen > 0 && totalLen < 2_500_000 else {
                break
            }
            let payload = Data(bytes[(offset + 20)..<(offset + 20 + payloadLen)])
            offset += 20 + payloadLen

            var fb = udpFrames[frameSeq] ?? UdpFrameBuffer(totalLen: totalLen, isH264: isH264, updatedAt: now)
            if fb.chunks[chunkOff] == nil {
                fb.chunks[chunkOff] = payload
                fb.bytesReceived += payload.count
            }
            fb.updatedAt = now
            udpFrames[frameSeq] = fb

            if isLast || fb.bytesReceived >= fb.totalLen {
                let sortedKeys = fb.chunks.keys.sorted()
                var assembled = Data(capacity: fb.totalLen)
                for k in sortedKeys {
                    if let chunk = fb.chunks[k] {
                        assembled.append(chunk)
                    }
                }
                udpFrames.removeValue(forKey: frameSeq)
                if assembled.count >= 2 {
                    let a0 = assembled[assembled.startIndex]
                    let a1 = assembled[assembled.startIndex + 1]
                    if a0 == 0xFF && a1 == 0xD8 {
                        decodeJpegAndDeliver(assembled)
                    } else if fb.isH264 || (assembled.count >= 4 && a0 == 0 && a1 == 0) {
                        h264Decoder?.decodeAnnexB(assembled)
                    }
                }
            }
        }

        // Prune incomplete stale UDP frame buffers (> 0.6s old)
        if udpFrames.count > 8 {
            udpFrames = udpFrames.filter { now - $0.value.updatedAt < 0.6 }
        }
    }

    private func readU16LE(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private func readU32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }

    // MARK: - Component C: Viidure / HiSnet / SigmaStar / Novatek HTTP Discovery & MJPEG Streamer
    private func probeHttpDiscoveryEndpoints(host: String, openPorts: [UInt16], gen: Int, completion: @escaping ([String]) -> Void) {
        var endpoints: [String] = []
        if openPorts.contains(80) {
            endpoints.append("http://\(host)/app/getmediainfo")
            endpoints.append("http://\(host)/cgi-bin/hisnet/getdeviceattr.cgi")
            endpoints.append("http://\(host)/cgi-bin/hisnet/getworkmode.cgi")
            endpoints.append("http://\(host)/cgi-bin/hisnet/workmodecmd.cgi?-cmd=START")
            endpoints.append("http://\(host)/?custom=1&cmd=3001&par=1")
            endpoints.append("http://\(host)/?custom=1&cmd=2015&par=1")
            endpoints.append("http://\(host)/cgi-bin/Config.cgi?action=get&property=Camera.Preview.RTSP.av")
            endpoints.append("http://\(host)/cgi-bin/Config.cgi?action=set&property=Camera.Preview.MJPEG.status&value=ON")
        }
        if openPorts.contains(8080) {
            endpoints.append("http://\(host):8080/app/getmediainfo")
        }

        let cfg = makeWifiUrlSessionConfig(requestTimeout: 2.0, resourceTimeout: 2.5)
        let sess = URLSession(configuration: cfg)

        let group = DispatchGroup()
        let outLock = NSLock()
        var discovered: [String] = []

        for urlStr in endpoints {
            guard let url = URL(string: urlStr) else { continue }
            group.enter()
            sess.dataTask(with: url) { [weak self] data, resp, err in
                defer { group.leave() }
                guard let self = self, gen == self.runGeneration else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                if let err = err {
                    self.appendLog("HTTP \(url.path) ⇒ lỗi (\(err.localizedDescription))")
                    return
                }
                let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let snippet = body.replacingOccurrences(of: "\n", with: " ").prefix(180)
                self.appendLog("HTTP \(code) \(url.path)\(url.query.map { "?\($0)" } ?? "") ⇒ \(snippet)")

                if code == 200 && !body.isEmpty {
                    let extracted = self.extractStreamUrlsFromHttpBody(body, host: host)
                    if !extracted.isEmpty {
                        outLock.lock()
                        for u in extracted where !discovered.contains(u) { discovered.append(u) }
                        outLock.unlock()
                    }
                }
            }.resume()
        }

        group.notify(queue: dashcamQueue) {
            sess.invalidateAndCancel()
            if !discovered.isEmpty {
                self.appendLog("Phát hiện stream URL từ API: \(discovered.joined(separator: ", "))")
            }
            completion(discovered)
        }
    }

    private func extractStreamUrlsFromHttpBody(_ body: String, host: String) -> [String] {
        var found: [String] = []
        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let info = json["info"] as? [String: Any]
            let portVal = (info?["port"] as? Int) ?? (info?["port"] as? String).flatMap { Int($0) }
            if let rtsp = (info?["rtsp"] as? String) ?? (json["rtsp"] as? String), rtsp.lowercased().hasPrefix("rtsp://") {
                if let p = portVal, !rtsp.dropFirst(7).contains(":") {
                    found.append("\(rtsp):\(p)/live")
                    found.append("\(rtsp):\(p)/")
                    found.append("\(rtsp):\(p)/stream")
                } else {
                    found.append(rtsp)
                }
            }
            if let u = (info?["url"] as? String) ?? (json["url"] as? String),
               (u.lowercased().hasPrefix("rtsp://") || u.lowercased().hasPrefix("http://")) {
                found.append(u)
            }
        }
        // Generic regex sweep for embedded rtsp:// or http:// stream links
        if let re = try? NSRegularExpression(pattern: "(?:rtsp|http)://[0-9a-zA-Z.:/_?&=-]+", options: .caseInsensitive) {
            let ns = body as NSString
            for m in re.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                let candidate = ns.substring(with: m.range)
                if candidate.contains(host) || candidate.lowercased().hasPrefix("rtsp://") {
                    if !found.contains(candidate) { found.append(candidate) }
                }
            }
        }
        return found
    }

    private func tryHttpMjpegUrlList(_ urls: [String], gen: Int, completion: @escaping (Bool) -> Void) {
        guard !urls.isEmpty else {
            completion(false)
            return
        }
        var idx = 0
        func next() {
            guard gen == self.runGeneration else { return }
            guard idx < urls.count else {
                completion(false)
                return
            }
            let urlStr = urls[idx]
            idx += 1
            guard let url = URL(string: urlStr) else {
                next()
                return
            }
            self.appendLog("Thử HTTP-MJPEG: \(urlStr)")
            self.updateState(.connecting("Đang thử HTTP-MJPEG…"))
            self.activeProtocolName = "HTTP-MJPEG"
            self.activeWinningUrl = urlStr
            self.mjpegBuffer.removeAll()
            self.totalFramesDecoded = 0

            self.mjpegTask?.cancel()
            self.mjpegSession?.invalidateAndCancel()

            let cfg = self.makeWifiUrlSessionConfig(requestTimeout: 3.5, resourceTimeout: 0)
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            self.mjpegSession = sess
            let task = sess.dataTask(with: url)
            self.mjpegTask = task
            task.resume()

            self.dashcamQueue.asyncAfter(deadline: .now() + 3.2) { [weak self] in
                guard let self = self, gen == self.runGeneration, self.mjpegTask === task else { return }
                if self.totalFramesDecoded > 0 {
                    completion(true)
                } else {
                    task.cancel()
                    sess.invalidateAndCancel()
                    self.mjpegTask = nil
                    self.mjpegSession = nil
                    next()
                }
            }
        }
        next()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        dashcamQueue.async { [weak self] in
            guard let self = self, session === self.mjpegSession else { return }
            self.mjpegBuffer.append(data)
            if self.mjpegBuffer.count > 2_000_000 {
                self.mjpegBuffer.removeFirst(self.mjpegBuffer.count - 512_000)
            }
            self.extractMjpegFrames()
        }
    }

    private func extractMjpegFrames() {
        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])
        while true {
            guard let startRange = mjpegBuffer.range(of: soi) else {
                if mjpegBuffer.count > 4 { mjpegBuffer.removeAll() }
                return
            }
            if startRange.lowerBound > mjpegBuffer.startIndex {
                mjpegBuffer.removeSubrange(mjpegBuffer.startIndex..<startRange.lowerBound)
            }
            guard let endRange = mjpegBuffer.range(of: eoi, options: [], in: (mjpegBuffer.startIndex + 2)..<mjpegBuffer.endIndex) else {
                return
            }
            let frameData = mjpegBuffer[mjpegBuffer.startIndex..<endRange.upperBound]
            mjpegBuffer.removeSubrange(mjpegBuffer.startIndex..<endRange.upperBound)
            if frameData.count > 800 {
                decodeJpegAndDeliver(Data(frameData))
            }
        }
    }

    // MARK: - Component D: Pure-Swift RTSP-over-TCP Interleaved Client
    private func tryRtspUrlList(_ urls: [String], gen: Int, completion: @escaping (Bool) -> Void) {
        var idx = 0
        func next() {
            guard gen == self.runGeneration else { return }
            guard idx < urls.count else {
                completion(false)
                return
            }
            let urlStr = urls[idx]
            idx += 1
            self.connectSingleRtsp(urlStr: urlStr, gen: gen) { [weak self] ok in
                guard let self = self, gen == self.runGeneration else { return }
                if ok {
                    completion(true)
                } else {
                    next()
                }
            }
        }
        next()
    }

    private func connectSingleRtsp(urlStr: String, gen: Int, onResult: @escaping (Bool) -> Void) {
        guard let comps = URLComponents(string: urlStr), let host = comps.host else {
            onResult(false)
            return
        }
        let port = UInt16(comps.port ?? 554)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onResult(false)
            return
        }

        appendLog("Thử RTSP: \(urlStr)")
        updateState(.connecting("Đang thử RTSP :\(port)…"))
        activeProtocolName = "RTSP/TCP"
        activeWinningUrl = urlStr
        rtspBaseUrl = urlStr
        rtspTrackUrl = urlStr
        rtspCSeq = 1
        rtspSessionId = nil
        rtspStage = 0
        rtspGotSdp = false
        rtspReceiveBuffer.removeAll()
        rtspFuBuffer.removeAll()
        totalFramesDecoded = 0
        h264Decoder?.reset()

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: makeWifiTcpParameters())
        activeTcpConnection = conn
        var resolved = false

        let fail: (String) -> Void = { [weak self] msg in
            guard let self = self, gen == self.runGeneration, !resolved else { return }
            resolved = true
            self.appendLog("  RTSP lỗi: \(msg)")
            self.keepAliveTimer?.cancel()
            self.keepAliveTimer = nil
            conn.cancel()
            if self.activeTcpConnection === conn { self.activeTcpConnection = nil }
            onResult(false)
        }

        conn.stateUpdateHandler = { [weak self] st in
            guard let self = self, gen == self.runGeneration else { return }
            switch st {
            case .ready:
                self.sendRtspRequest(method: "OPTIONS", url: urlStr, extraHeaders: [], over: conn)
                self.receiveRtspLoop(on: conn, gen: gen, onFail: fail)

                self.dashcamQueue.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                    guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn, !resolved else { return }
                    if self.totalFramesDecoded > 0 {
                        resolved = true
                        onResult(true)
                    } else {
                        fail("Timeout không có khung hình")
                    }
                }
            case .failed(let err):
                fail(err.localizedDescription)
            default:
                break
            }
        }
        conn.start(queue: dashcamQueue)
    }

    private func sendRtspRequest(method: String, url: String, extraHeaders: [String], over conn: NWConnection) {
        var lines = [
            "\(method) \(url) RTSP/1.0",
            "CSeq: \(rtspCSeq)",
            "User-Agent: LaneViewPro/2.9.0"
        ]
        rtspCSeq += 1
        if let sid = rtspSessionId {
            lines.append("Session: \(sid)")
        }
        lines.append(contentsOf: extraHeaders)
        let reqStr = lines.joined(separator: "\r\n") + "\r\n\r\n"
        if let data = reqStr.data(using: .utf8) {
            conn.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    private func receiveRtspLoop(on conn: NWConnection, gen: Int, onFail: @escaping (String) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isComplete, error in
            guard let self = self, gen == self.runGeneration else { return }
            if let d = data, !d.isEmpty {
                self.rtspReceiveBuffer.append(d)
                self.drainRtspBuffer(on: conn, gen: gen, onFail: onFail)
            }
            if error == nil && !isComplete && self.activeTcpConnection === conn {
                self.receiveRtspLoop(on: conn, gen: gen, onFail: onFail)
            }
        }
    }

    private func drainRtspBuffer(on conn: NWConnection, gen: Int, onFail: @escaping (String) -> Void) {
        while !rtspReceiveBuffer.isEmpty {
            let start = rtspReceiveBuffer.startIndex
            let first = rtspReceiveBuffer[start]

            // Interleaved RTP binary packet: '$' (0x24) + channel + u16 BE length + payload
            if first == 0x24 {
                guard rtspReceiveBuffer.count >= 4 else { return }
                let ch = rtspReceiveBuffer[start + 1]
                let len = (Int(rtspReceiveBuffer[start + 2]) << 8) | Int(rtspReceiveBuffer[start + 3])
                guard rtspReceiveBuffer.count >= 4 + len else { return }
                let payload = Data(rtspReceiveBuffer[(start + 4)..<(start + 4 + len)])
                rtspReceiveBuffer.removeSubrange(start..<(start + 4 + len))
                if ch == 0 {
                    parseRtpPayload(payload)
                }
                continue
            }

            // RTSP ASCII response header
            guard let headerEnd = rtspReceiveBuffer.range(of: Data("\r\n\r\n".utf8)) else {
                return
            }
            let headerData = rtspReceiveBuffer[start..<headerEnd.lowerBound]
            guard let headerText = String(data: headerData, encoding: .utf8) else {
                rtspReceiveBuffer.removeSubrange(start..<headerEnd.upperBound)
                continue
            }

            var contentLen = 0
            for line in headerText.components(separatedBy: "\r\n") {
                if line.lowercased().hasPrefix("content-length:") {
                    let v = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                    contentLen = Int(v) ?? 0
                } else if line.lowercased().hasPrefix("session:") {
                    let rawSid = line.dropFirst("session:".count).trimmingCharacters(in: .whitespaces)
                    rtspSessionId = rawSid.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
                }
            }

            let bodyStart = headerEnd.upperBound
            let needed = rtspReceiveBuffer.distance(from: start, to: bodyStart) + contentLen
            guard rtspReceiveBuffer.count >= needed else { return }

            let bodyData = contentLen > 0 ? Data(rtspReceiveBuffer[bodyStart..<(bodyStart + contentLen)]) : Data()
            rtspReceiveBuffer.removeSubrange(start..<(start + needed))
            handleRtspResponse(header: headerText, body: bodyData, on: conn, gen: gen, onFail: onFail)
        }
    }

    private func handleRtspResponse(header: String, body: Data, on conn: NWConnection, gen: Int, onFail: @escaping (String) -> Void) {
        let statusLine = header.components(separatedBy: "\r\n").first ?? ""
        if !statusLine.contains("200") {
            onFail(statusLine)
            return
        }

        if rtspStage == 0 {
            rtspStage = 1
            sendRtspRequest(method: "DESCRIBE", url: rtspBaseUrl, extraHeaders: ["Accept: application/sdp"], over: conn)
        } else if rtspStage == 1 {
            rtspStage = 2
            let sdp = String(data: body, encoding: .utf8) ?? ""
            parseRtspSdp(sdp)
            sendRtspRequest(
                method: "SETUP",
                url: rtspTrackUrl,
                extraHeaders: ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"],
                over: conn
            )
        } else if rtspStage == 2 {
            rtspStage = 3
            sendRtspRequest(method: "PLAY", url: rtspBaseUrl, extraHeaders: ["Range: npt=0.000-"], over: conn)

            let ka = DispatchSource.makeTimerSource(queue: dashcamQueue)
            ka.schedule(deadline: .now() + 20.0, repeating: 20.0)
            ka.setEventHandler { [weak self] in
                guard let self = self, gen == self.runGeneration, self.activeTcpConnection === conn else { return }
                self.sendRtspRequest(method: "OPTIONS", url: self.rtspBaseUrl, extraHeaders: [], over: conn)
            }
            ka.resume()
            keepAliveTimer = ka
        }
    }

    private func parseRtspSdp(_ sdp: String) {
        rtspGotSdp = true
        var inVideo = false
        for rawLine in sdp.components(separatedBy: CharacterSet.newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("m=video") {
                inVideo = true
            } else if line.hasPrefix("m=") {
                inVideo = false
            } else if inVideo && line.hasPrefix("a=control:") {
                let ctrl = String(line.dropFirst("a=control:".count))
                if ctrl.lowercased().hasPrefix("rtsp://") {
                    rtspTrackUrl = ctrl
                } else if !ctrl.isEmpty && ctrl != "*" {
                    let base = rtspBaseUrl.hasSuffix("/") ? rtspBaseUrl : rtspBaseUrl + "/"
                    rtspTrackUrl = base + (ctrl.hasPrefix("/") ? String(ctrl.dropFirst()) : ctrl)
                }
            } else if inVideo && line.contains("sprop-parameter-sets=") {
                if let range = line.range(of: "sprop-parameter-sets=") {
                    let rest = String(line[range.upperBound...]).components(separatedBy: ";").first ?? ""
                    let parts = rest.components(separatedBy: ",")
                    if parts.count >= 2,
                       let spsData = Data(base64Encoded: parts[0]),
                       let ppsData = Data(base64Encoded: parts[1]) {
                        h264Decoder?.setParameterSets(sps: spsData, pps: ppsData)
                        appendLog("SDP: nạp SPS (\(spsData.count)B) / PPS (\(ppsData.count)B) thành công")
                    }
                }
            }
        }
    }

    private func parseRtpPayload(_ rtp: Data) {
        guard rtp.count > 12 else { return }
        let bytes = [UInt8](rtp)
        let cc = Int(bytes[0] & 0x0F)
        let hasExt = (bytes[0] & 0x10) != 0
        var off = 12 + cc * 4
        if hasExt {
            guard off + 4 <= bytes.count else { return }
            let extWords = (Int(bytes[off + 2]) << 8) | Int(bytes[off + 3])
            off += 4 + extWords * 4
        }
        guard off < bytes.count else { return }

        let nalByte = bytes[off]
        let nalType = nalByte & 0x1F

        if nalType >= 1 && nalType <= 23 {
            h264Decoder?.decodeNAL(Data(bytes[off..<bytes.count]))
        } else if nalType == 24 {
            // STAP-A aggregation packet
            var p = off + 1
            while p + 2 <= bytes.count {
                let sz = (Int(bytes[p]) << 8) | Int(bytes[p + 1])
                p += 2
                guard p + sz <= bytes.count else { break }
                h264Decoder?.decodeNAL(Data(bytes[p..<(p + sz)]))
                p += sz
            }
        } else if nalType == 28 && off + 2 <= bytes.count {
            // FU-A fragmented unit
            let fuHeader = bytes[off + 1]
            let isStart = (fuHeader & 0x80) != 0
            let isEnd = (fuHeader & 0x40) != 0
            let origNalHeader = (nalByte & 0xE0) | (fuHeader & 0x1F)
            if isStart {
                rtspFuBuffer.removeAll(keepingCapacity: true)
                rtspFuBuffer.append(origNalHeader)
                rtspFuBuffer.append(contentsOf: bytes[(off + 2)..<bytes.count])
            } else if !rtspFuBuffer.isEmpty {
                rtspFuBuffer.append(contentsOf: bytes[(off + 2)..<bytes.count])
            }
            if isEnd && !rtspFuBuffer.isEmpty {
                let complete = rtspFuBuffer
                rtspFuBuffer.removeAll(keepingCapacity: true)
                h264Decoder?.decodeNAL(complete)
            }
        }
    }

    // MARK: - Frame Conversion & Delivery into AdasVisionEngine + PiP
    private func decodeJpegAndDeliver(_ jpegData: Data) {
        guard let img = UIImage(data: jpegData), let cg = img.cgImage else { return }
        guard let pb = makeBgraPixelBuffer(from: cg) else { return }
        deliverDecodedPixelBuffer(pb, previewImage: img)
    }

    private func handleDecodedHardwareFrame(_ pb: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        var preview: UIImage? = nil
        if now - lastPreviewPostedAt >= 0.10 {
            preview = makePreviewImage(from: pb)
        }
        deliverDecodedPixelBuffer(pb, previewImage: preview)
    }

    private func deliverDecodedPixelBuffer(_ pb: CVPixelBuffer, previewImage: UIImage?) {
        let now = CACurrentMediaTime()
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        totalFramesDecoded &+= 1
        lastFrameDeliveredAt = now

        if currentResolutionText.isEmpty || totalFramesDecoded == 1 {
            currentResolutionText = "\(w)×\(h)"
            appendLog("Đã nhận hình live (\(activeProtocolName)) độ phân giải \(currentResolutionText)!")
            updateState(.streaming(protocolName: activeProtocolName, resolution: currentResolutionText))
            if !activeProtocolName.isEmpty && !activeWinningUrl.isEmpty {
                AppTheme.dashcamLastWorkingProto = activeProtocolName
                AppTheme.dashcamLastWorkingUrl = activeWinningUrl
                appendLog("Đã lưu cấu hình chạy tốt: \(activeProtocolName) → \(activeWinningUrl)")
            }
            selfHealReconnectCount = 0
            startWatchdogIfNeeded(gen: runGeneration)
        }

        if let img = previewImage, now - lastPreviewPostedAt >= 0.095 {
            lastPreviewPostedAt = now
            lock.lock()
            _latestPreviewImage = img
            lock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: DashcamStreamEngine.frameDidUpdateNotification, object: nil)
            }
        }

        AdasVisionEngine.shared.processExternalFrame(
            pb,
            sourceId: "wifi_dashcam_\(activeHost)",
            knownLongFovDeg: 112.0,
            timestamp: now
        )
    }

    private func makeBgraPixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        let width = cgImage.width
        let height = cgImage.height
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        var pbOpt: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pbOpt
        )
        guard status == kCVReturnSuccess, let pb = pbOpt else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pb
    }

    private func startWatchdogIfNeeded(gen: Int) {
        watchdogTimer?.cancel()
        let wt = DispatchSource.makeTimerSource(queue: dashcamQueue)
        wt.schedule(deadline: .now() + 3.0, repeating: 3.0)
        wt.setEventHandler { [weak self] in
            guard let self = self, gen == self.runGeneration, self.isStreaming else { return }
            let idleSec = CACurrentMediaTime() - self.lastFrameDeliveredAt
            if idleSec > 7.0 {
                if self.selfHealReconnectCount < 3 {
                    self.selfHealReconnectCount += 1
                    self.appendLog("Mất luồng video > 7s — tự động dò & kết nối lại (lần \(self.selfHealReconnectCount)/3)...")
                    if self.selfHealReconnectCount >= 2 {
                        AppTheme.dashcamLastWorkingProto = ""
                        AppTheme.dashcamLastWorkingUrl = ""
                    }
                    let host = self.activeHost
                    self.stopInternal(setIdle: false)
                    self.runGeneration &+= 1
                    let newGen = self.runGeneration
                    self.totalFramesDecoded = 0
                    self.currentResolutionText = ""
                    self.updateState(.scanning("Đang tự kết nối lại \(host)…"))
                    self.runAutoDiscoveryPipeline(host: host, gen: newGen)
                } else {
                    self.appendLog("Đã thử tự kết nối lại 3 lần không thành công.")
                    self.stopInternal(setIdle: false)
                    self.updateState(.failed("Mất tín hiệu camera (hãy quét lại)"))
                }
            }
        }
        wt.resume()
        watchdogTimer = wt
    }

    private func makePreviewImage(from pb: CVPixelBuffer) -> UIImage? {
        var cgImg: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &cgImg)
        guard let cg = cgImg else { return nil }
        return UIImage(cgImage: cg)
    }
}
