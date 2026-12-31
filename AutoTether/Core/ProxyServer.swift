import Foundation
import Network

struct LogEntry: Identifiable, Hashable {
    let id = UUID()
    let text: String
}

struct ThroughputSample: Identifiable, Hashable {
    let id: Int
    let upBps: Double
    let downBps: Double
}

struct DomainTraffic: Identifiable, Hashable {
    var id: String { domain }
    let domain: String
    let bytes: Int64
}

/// Conservative telemetry, analytics, and ad-domain blocklist to reduce wasted cellular data.
private enum TelemetryBlocker {
    private static let exactOrSuffixHosts: [String] = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "google-analytics.com",
        "googletagmanager.com",
        "app-measurement.com",
        "crashlytics.com",
        "firebaselogging-pa.googleapis.com",
        "adservice.google.com",
        "ads.pubmatic.com",
        "adnxs.com",
        "adsrvr.org",
        "taboola.com",
        "outbrain.com",
        "scorecardresearch.com",
        "quantserve.com",
        "hotjar.com",
        "mixpanel.com",
        "segment.io",
        "segment.com",
        "amplitude.com",
        "appsflyer.com",
        "adjust.com",
        "branch.io",
        "bugsnag.com",
        "sentry.io",
        "umeng.com",
        "cnzz.com",
        "log.aliyuncs.com",
        "telemetry.microsoft.com",
        "vortex.data.microsoft.com"
    ]

    static func shouldBlock(host: String) -> Bool {
        let lower = host.lowercased()
        for blocked in exactOrSuffixHosts {
            if lower == blocked || lower.hasSuffix("." + blocked) {
                return true
            }
        }
        return false
    }

    static func normalizeDomain(_ host: String) -> String {
        let lower = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.isEmpty { return "unknown" }
        // Keep IPv4/IPv6 literals as-is
        if lower.contains(":") || lower.allSatisfy({ $0.isNumber || $0 == "." }) {
            return lower
        }
        let parts = lower.split(separator: ".")
        guard parts.count > 2 else { return lower }
        let secondLast = parts[parts.count - 2]
        let last = parts[parts.count - 1]
        // Preserve multi-part public suffixes like .co.uk, .com.my, .com.au
        let commonSecondLevel: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac"]
        if last.count == 2 && commonSecondLevel.contains(String(secondLast)) && parts.count >= 3 {
            return parts.suffix(3).joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }
}

/// Dual SOCKS5 + HTTP proxy + AutoTether Protocol v2 control server on TCP port 29080.
/// Listens on Wi-Fi (for Wireless CarPlay head units) and routes all outbound connections
/// strictly over cellular (`NWParameters.requiredInterfaceType = .cellular`).
final class ProxyServer: ObservableObject {
    static let proxyPort: UInt16 = 29080
    static let announcePort: UInt16 = 29081
    static let maxConnections = 128

    @Published var isRunning = false
    @Published var wifiIP: String = "-"
    @Published var wifiConnected = false
    @Published var cellularAvailable = false
    @Published var activeConnections = 0
    @Published var totalConnections = 0
    @Published var refusedConnections = 0
    @Published var bytesUp: Int64 = 0
    @Published var bytesDown: Int64 = 0
    @Published var sessionStart: Date? = nil
    @Published var sessionElapsed: TimeInterval = 0
    @Published var speedUpBps: Double = 0
    @Published var speedDownBps: Double = 0
    @Published var throughputHistory: [ThroughputSample] = []
    @Published var topDomains: [DomainTraffic] = []
    @Published var blockedRequests: Int = 0
    @Published var logs: [LogEntry] = []

    var onTrafficDelta: ((Int64, Int64) -> Void)?
    var onCarLoggedIn: (() -> Void)?
    var onWiFiStatusChanged: ((Bool) -> Void)?

    let auth: Auth
    private let queue = DispatchQueue(label: "dev.autotether.ios.proxy", qos: .userInitiated)
    private var listener: NWListener?
    private var pathMonitor: NWPathMonitor?
    private var wifiMonitor: NWPathMonitor?
    private var announceTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var activeClients: [ObjectIdentifier: ClientSession] = [:]
    private var currentSubnets: [LocalWiFiAddress] = []
    private var cellularUp = false
    private var blockTelemetryAdsEnabled = true

    // Queue-isolated counters flushed to @Published every 0.5s to avoid main-thread flooding
    private var qTotalConnections = 0
    private var qRefusedConnections = 0
    private var qBytesUp: Int64 = 0
    private var qBytesDown: Int64 = 0
    private var qLastFlushedUp: Int64 = 0
    private var qLastFlushedDown: Int64 = 0
    private var qLastSampleUp: Int64 = 0
    private var qLastSampleDown: Int64 = 0
    private var qLastSampleTime = Date()
    private var qSampleIndex = 0
    private var qHistory: [ThroughputSample] = []
    private var qDomainBytes: [String: Int64] = [:]
    private var qBlockedRequests = 0
    private var qSessionStart: Date? = nil
    private var qTickCount = 0

    init(auth: Auth) {
        self.auth = auth
        startPathMonitor()
    }

    deinit {
        stop()
        pathMonitor?.cancel()
        wifiMonitor?.cancel()
    }

    func setBlockTelemetryAds(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.blockTelemetryAdsEnabled = enabled
        }
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor(requiredInterfaceType: .cellular)
        monitor.pathUpdateHandler = { [weak self] path in
            let avail = path.status == .satisfied
            self?.queue.async {
                self?.cellularUp = avail
                DispatchQueue.main.async {
                    self?.cellularAvailable = avail
                }
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor

        // Watch Wi-Fi so if AutoTether starts before CarPlay links up, it announces immediately once CarPlay Wi-Fi comes online.
        let wMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
        wMonitor.pathUpdateHandler = { [weak self] path in
            let isUp = path.status == .satisfied
            self?.queue.async {
                guard let self = self else { return }
                self.refreshWiFiAddressesLocked()
                let hasWiFi = isUp && !self.currentSubnets.isEmpty
                DispatchQueue.main.async {
                    self.wifiConnected = hasWiFi
                    self.onWiFiStatusChanged?(hasWiFi)
                }
                if isUp && self.listener != nil {
                    self.broadcastAnnounceLocked()
                }
            }
        }
        wMonitor.start(queue: queue)
        wifiMonitor = wMonitor
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self, self.listener == nil else { return }
            self.refreshWiFiAddressesLocked()
            self.auth.reset()

            // Reset per-session metrics cleanly
            let now = Date()
            self.qSessionStart = now
            self.qTotalConnections = 0
            self.qRefusedConnections = 0
            self.qBytesUp = 0
            self.qBytesDown = 0
            self.qLastFlushedUp = 0
            self.qLastFlushedDown = 0
            self.qLastSampleUp = 0
            self.qLastSampleDown = 0
            self.qLastSampleTime = now
            self.qSampleIndex = 0
            self.qHistory = []
            self.qDomainBytes.removeAll()
            self.qBlockedRequests = 0
            self.qTickCount = 0

            DispatchQueue.main.async {
                self.sessionStart = now
                self.sessionElapsed = 0
                self.totalConnections = 0
                self.refusedConnections = 0
                self.bytesUp = 0
                self.bytesDown = 0
                self.speedUpBps = 0
                self.speedDownBps = 0
                self.throughputHistory = []
                self.topDomains = []
                self.blockedRequests = 0
            }

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.includePeerToPeer = false
            // Accept incoming connections from the car over Wi-Fi
            params.prohibitedInterfaceTypes = [.cellular]

            do {
                guard let port = NWEndpoint.Port(rawValue: ProxyServer.proxyPort) else { return }
                let nwListener = try NWListener(using: params, on: port)
                nwListener.stateUpdateHandler = { [weak self] state in
                    self?.handleListenerState(state)
                }
                nwListener.newConnectionHandler = { [weak self] conn in
                    self?.handleNewConnection(conn)
                }
                nwListener.start(queue: self.queue)
                self.listener = nwListener
                self.startStatsTimerLocked()
                self.log("Starting proxy on port \(ProxyServer.proxyPort)...")
            } catch {
                self.log("Failed to start listener: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.announceTimer?.cancel()
            self.announceTimer = nil
            self.statsTimer?.cancel()
            self.statsTimer = nil
            self.listener?.cancel()
            self.listener = nil
            for (_, session) in self.activeClients {
                session.close()
            }
            self.activeClients.removeAll()
            self.auth.reset()
            self.qSessionStart = nil
            let deltaUp = self.qBytesUp - self.qLastFlushedUp
            let deltaDown = self.qBytesDown - self.qLastFlushedDown
            self.qLastFlushedUp = self.qBytesUp
            self.qLastFlushedDown = self.qBytesDown
            DispatchQueue.main.async {
                if deltaUp > 0 || deltaDown > 0 {
                    self.onTrafficDelta?(deltaUp, deltaDown)
                }
                self.isRunning = false
                self.activeConnections = 0
                self.speedUpBps = 0
                self.speedDownBps = 0
            }
            self.log("Proxy stopped.")
        }
    }

    func sendAnnounceNow() {
        queue.async { [weak self] in
            self?.broadcastAnnounceLocked()
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            refreshWiFiAddressesLocked()
            DispatchQueue.main.async { self.isRunning = true }
            let ipText = currentSubnets.first?.ipAddress ?? "Wi-Fi not joined"
            log("Listening on \(ipText):\(ProxyServer.proxyPort) (outbound: cellular)")
            startAnnounceLoopLocked()
        case .failed(let error):
            log("Listener failed: \(error.localizedDescription)")
            stop()
        case .cancelled:
            DispatchQueue.main.async { self.isRunning = false }
        default:
            break
        }
    }

    private func refreshWiFiAddressesLocked() {
        let addrs = NetworkHelpers.wifiAddresses()
        currentSubnets = addrs
        let display = addrs.first?.ipAddress ?? "No Wi-Fi IP"
        let hasAddr = !addrs.isEmpty
        DispatchQueue.main.async {
            self.wifiIP = display
            self.wifiConnected = hasAddr
        }
    }

    private func startStatsTimerLocked() {
        statsTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let now = Date()
            self.qTickCount += 1

            // Close stalled/idle sessions
            for (_, session) in self.activeClients {
                if session.isExpired(now: now) {
                    session.close()
                }
            }

            let active = self.activeClients.count
            let total = self.qTotalConnections
            let refused = self.qRefusedConnections
            let up = self.qBytesUp
            let down = self.qBytesDown
            let blocked = self.qBlockedRequests
            let elapsed = self.qSessionStart.map { now.timeIntervalSince($0) } ?? 0

            let deltaUp = up - self.qLastFlushedUp
            let deltaDown = down - self.qLastFlushedDown
            self.qLastFlushedUp = up
            self.qLastFlushedDown = down

            // Update throughput sparkline every 1.0s (every 2 ticks)
            var updatedHistory: [ThroughputSample]? = nil
            var upBps: Double? = nil
            var downBps: Double? = nil
            var updatedDomains: [DomainTraffic]? = nil

            if self.qTickCount % 2 == 0 {
                let dt = max(0.5, now.timeIntervalSince(self.qLastSampleTime))
                let sUp = Double(max(0, up - self.qLastSampleUp)) / dt
                let sDown = Double(max(0, down - self.qLastSampleDown)) / dt
                self.qLastSampleUp = up
                self.qLastSampleDown = down
                self.qLastSampleTime = now

                self.qSampleIndex += 1
                self.qHistory.append(ThroughputSample(id: self.qSampleIndex, upBps: sUp, downBps: sDown))
                if self.qHistory.count > 40 {
                    self.qHistory.removeFirst(self.qHistory.count - 40)
                }
                updatedHistory = self.qHistory
                upBps = sUp
                downBps = sDown

                // Keep dictionary bounded to avoid unbounded memory growth on long trips
                if self.qDomainBytes.count > 120 {
                    let top = self.qDomainBytes.sorted { $0.value > $1.value }.prefix(60)
                    self.qDomainBytes = Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
                }
                updatedDomains = self.qDomainBytes
                    .sorted { $0.value > $1.value }
                    .prefix(5)
                    .map { DomainTraffic(domain: $0.key, bytes: $0.value) }
            }

            DispatchQueue.main.async {
                self.activeConnections = active
                self.totalConnections = total
                self.refusedConnections = refused
                self.bytesUp = up
                self.bytesDown = down
                self.blockedRequests = blocked
                self.sessionElapsed = elapsed
                if let hist = updatedHistory, let u = upBps, let d = downBps {
                    self.throughputHistory = hist
                    self.speedUpBps = u
                    self.speedDownBps = d
                }
                if let domains = updatedDomains {
                    self.topDomains = domains
                }
                if deltaUp > 0 || deltaDown > 0 {
                    self.onTrafficDelta?(deltaUp, deltaDown)
                }
            }
        }
        timer.resume()
        statsTimer = timer
    }

    private func startAnnounceLoopLocked() {
        announceTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 5.0)
        timer.setEventHandler { [weak self] in
            self?.refreshWiFiAddressesLocked()
            self?.broadcastAnnounceLocked()
        }
        timer.resume()
        announceTimer = timer
    }

    private func broadcastAnnounceLocked() {
        guard auth.isPaired else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        for iface in currentSubnets {
            guard let payload = auth.announcePayload(
                phoneIP: iface.ipAddress,
                port: Int(ProxyServer.proxyPort),
                timeMs: nowMs
            ) else { continue }
            if let gw = iface.guessedGateway, gw != iface.ipAddress {
                NetworkHelpers.sendUDPAnnounce(
                    payload: payload,
                    from: iface.ipAddress,
                    to: gw,
                    port: ProxyServer.announcePort
                )
            }
            if let bcast = iface.broadcastAddress {
                NetworkHelpers.sendUDPAnnounce(
                    payload: payload,
                    from: iface.ipAddress,
                    to: bcast,
                    port: ProxyServer.announcePort
                )
            }
        }
    }

    private func handleNewConnection(_ conn: NWConnection) {
        if activeClients.count >= ProxyServer.maxConnections {
            qRefusedConnections += 1
            conn.cancel()
            return
        }
        let clientIP = extractIP(from: conn.endpoint)
        let session = ClientSession(
            client: conn,
            clientIP: clientIP,
            queue: queue,
            auth: auth,
            isCellularAvailable: { [weak self] in self?.cellularUp ?? false },
            isDestinationBlocked: { [weak self] host in
                guard let self = self else { return true }
                if IPv4.isBlockedDestination(host) { return true }
                for s in self.currentSubnets where s.contains(ip: host) { return true }
                if self.blockTelemetryAdsEnabled && TelemetryBlocker.shouldBlock(host: host) {
                    self.qBlockedRequests += 1
                    return true
                }
                return false
            },
            onBytes: { [weak self] up, down, domain in
                guard let self = self else { return }
                self.qBytesUp += up
                self.qBytesDown += down
                if let domain = domain, !domain.isEmpty {
                    let sum = up + down
                    if sum > 0 {
                        self.qDomainBytes[domain, default: 0] += sum
                    }
                }
            },
            onRefused: { [weak self] in
                self?.qRefusedConnections += 1
            },
            onCarLogin: { [weak self] in
                DispatchQueue.main.async {
                    self?.onCarLoggedIn?()
                }
            },
            onLog: { [weak self] msg in self?.log(msg) },
            onClose: { [weak self] id in
                self?.activeClients.removeValue(forKey: id)
            }
        )
        activeClients[ObjectIdentifier(session)] = session
        qTotalConnections += 1
        session.start()
    }

    private func extractIP(from endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, _) = endpoint {
            var raw = "\(host)"
            if let pct = raw.firstIndex(of: "%") {
                raw = String(raw[..<pct])
            }
            if raw.hasPrefix("::ffff:") {
                raw = String(raw.dropFirst(7))
            }
            return raw
        }
        return "0.0.0.0"
    }

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let entry = LogEntry(text: "[\(formatter.string(from: Date()))] \(message)")
        DispatchQueue.main.async {
            self.logs.append(entry)
            if self.logs.count > 120 {
                self.logs.removeFirst(self.logs.count - 120)
            }
        }
    }
}

// MARK: - Per-Client Proxy & Control Session

private final class ClientSession {
    private enum State {
        case handshake
        case socksAuth
        case socksRequest
        case connecting
        case relaying
        case closing
        case closed
    }

    private enum ProtocolKind {
        case unknown, socks5, http
    }

    private let client: NWConnection
    private let clientIP: String
    private let queue: DispatchQueue
    private let auth: Auth
    private let isCellularAvailable: () -> Bool
    private let isDestinationBlocked: (String) -> Bool
    private let onBytes: (Int64, Int64, String?) -> Void
    private let onRefused: () -> Void
    private let onCarLogin: () -> Void
    private let onLog: (String) -> Void
    private let onClose: (ObjectIdentifier) -> Void

    private var remote: NWConnection?
    private var state: State = .handshake
    private var proto: ProtocolKind = .unknown
    // Always use [UInt8] (guaranteed 0-based indexing after removeFirst, unlike Swift Data slices!)
    private var buffer: [UInt8] = []
    private var isHttpConnect = false
    private var pendingForwardPayload: Data?
    private var targetDomain: String?
    private var lastActivity = Date()
    private var clientHalfClosed = false

    init(
        client: NWConnection,
        clientIP: String,
        queue: DispatchQueue,
        auth: Auth,
        isCellularAvailable: @escaping () -> Bool,
        isDestinationBlocked: @escaping (String) -> Bool,
        onBytes: @escaping (Int64, Int64, String?) -> Void,
        onRefused: @escaping () -> Void,
        onCarLogin: @escaping () -> Void,
        onLog: @escaping (String) -> Void,
        onClose: @escaping (ObjectIdentifier) -> Void
    ) {
        self.client = client
        self.clientIP = clientIP
        self.queue = queue
        self.auth = auth
        self.isCellularAvailable = isCellularAvailable
        self.isDestinationBlocked = isDestinationBlocked
        self.onBytes = onBytes
        self.onRefused = onRefused
        self.onCarLogin = onCarLogin
        self.onLog = onLog
        self.onClose = onClose
    }

    func isExpired(now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(lastActivity)
        switch state {
        case .relaying: return elapsed > (clientHalfClosed ? 5 : 90)
        case .closing: return elapsed > 5
        case .closed: return true
        default: return elapsed > 20 // 20s handshake/connect timeout
        }
    }

    func start() {
        lastActivity = Date()
        client.stateUpdateHandler = { [weak self] st in
            switch st {
            case .ready:
                self?.receiveClientData()
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        client.start(queue: queue)
    }

    func close() {
        guard state != .closed else { return }
        state = .closed
        buffer.removeAll(keepingCapacity: false)
        pendingForwardPayload = nil
        client.stateUpdateHandler = nil
        client.cancel()
        remote?.stateUpdateHandler = nil
        remote?.cancel()
        remote = nil
        onClose(ObjectIdentifier(self))
    }

    private func receiveClientData() {
        guard state != .closed && state != .closing else { return }
        client.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isComplete, error in
            guard let self = self, self.state != .closed && self.state != .closing else { return }
            self.lastActivity = Date()
            if let data = data, !data.isEmpty {
                if self.state == .relaying {
                    self.onBytes(Int64(data.count), 0, self.targetDomain)
                    if isComplete { self.clientHalfClosed = true }
                    let ctx: NWConnection.ContentContext = isComplete ? .finalMessage : .defaultMessage
                    self.remote?.send(content: data, contentContext: ctx, isComplete: isComplete, completion: .contentProcessed { [weak self] sendErr in
                        guard let self = self, self.state != .closed else { return }
                        if sendErr != nil || error != nil { self.close(); return }
                        if !isComplete { self.receiveClientData() }
                    })
                    return
                } else {
                    self.buffer.append(contentsOf: data)
                    self.processHandshake()
                }
            }
            if error != nil {
                self.close()
                return
            }
            if isComplete {
                if self.state == .relaying {
                    self.clientHalfClosed = true
                    self.remote?.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] err in
                        if err != nil { self?.close() }
                    })
                } else if self.state != .closing {
                    self.close()
                }
                return
            }
            if self.state != .connecting && self.state != .closing && self.state != .closed {
                self.receiveClientData()
            }
        }
    }

    private func processHandshake() {
        guard !buffer.isEmpty else { return }
        if proto == .unknown {
            proto = (buffer[0] == 5) ? .socks5 : .http
        }
        if proto == .socks5 {
            processSocks5()
        } else {
            processHTTP()
        }
    }

    // MARK: - SOCKS5

    private func processSocks5() {
        while state != .closed && state != .closing && state != .connecting && state != .relaying {
            if state == .handshake {
                guard buffer.count >= 2 else { return }
                let n = Int(buffer[1])
                guard buffer.count >= 2 + n else { return }
                let methods = buffer[2..<(2 + n)]
                let hasNoAuth = methods.contains(0)
                let hasUserPass = methods.contains(2)
                buffer.removeFirst(2 + n)

                if hasNoAuth && auth.isLoggedIn(clientIP) {
                    sendClient(Data([5, 0]))
                    state = .socksRequest
                } else if hasUserPass {
                    sendClient(Data([5, 2]))
                    state = .socksAuth
                } else {
                    onRefused()
                    sendClientAndClose(Data([5, 0xFF]))
                    return
                }
            } else if state == .socksAuth {
                guard buffer.count >= 2 else { return }
                let ulen = Int(buffer[1])
                guard buffer.count >= 3 + ulen else { return }
                let plen = Int(buffer[2 + ulen])
                guard buffer.count >= 3 + ulen + plen else { return }
                let u = String(bytes: buffer[2..<(2 + ulen)], encoding: .utf8) ?? ""
                let p = String(bytes: buffer[(3 + ulen)..<(3 + ulen + plen)], encoding: .utf8) ?? ""
                buffer.removeFirst(3 + ulen + plen)

                if auth.checkUserPass(user: u, pass: p) {
                    sendClient(Data([1, 0]))
                    state = .socksRequest
                } else {
                    onRefused()
                    sendClientAndClose(Data([1, 1]))
                    return
                }
            } else if state == .socksRequest {
                guard buffer.count >= 5 else { return }
                let cmd = buffer[1]
                let atyp = buffer[3]
                let reqLen: Int
                if atyp == 1 { reqLen = 4 + 4 + 2 }
                else if atyp == 4 { reqLen = 4 + 16 + 2 }
                else if atyp == 3 { reqLen = 5 + Int(buffer[4]) + 2 }
                else { sendClientAndClose(socksReplyBytes(rep: 8)); return }
                guard buffer.count >= reqLen else { return }

                let host: String
                if atyp == 3 {
                    host = String(bytes: buffer[5..<(reqLen - 2)], encoding: .isoLatin1) ?? ""
                } else if atyp == 1 {
                    host = "\(buffer[4]).\(buffer[5]).\(buffer[6]).\(buffer[7])"
                } else {
                    var addr6 = in6_addr()
                    let raw6 = Array(buffer[4..<20])
                    withUnsafeMutableBytes(of: &addr6) { dst in
                        raw6.withUnsafeBytes { src in
                            dst.copyMemory(from: src)
                        }
                    }
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    inet_ntop(AF_INET6, &addr6, &buf, socklen_t(INET6_ADDRSTRLEN))
                    host = String(cString: buf)
                }
                let port = (UInt16(buffer[reqLen - 2]) << 8) | UInt16(buffer[reqLen - 1])
                buffer.removeFirst(reqLen)

                guard cmd == 1 else { sendClientAndClose(socksReplyBytes(rep: 7)); return }
                guard !host.isEmpty && port > 0 else { sendClientAndClose(socksReplyBytes(rep: 1)); return }
                connectUpstream(host: host, port: port)
                return
            }
        }
    }

    private func socksReplyBytes(rep: UInt8) -> Data {
        Data([5, rep, 0, 1, 0, 0, 0, 0, 0, 0])
    }

    // MARK: - HTTP Proxy & AutoTether Control Endpoints

    private func findHeaderEnd() -> Int? {
        guard buffer.count >= 4 else { return nil }
        for i in 3..<buffer.count {
            if buffer[i] == 10 && buffer[i - 1] == 13 && buffer[i - 2] == 10 && buffer[i - 3] == 13 {
                return i + 1
            }
        }
        return nil
    }

    private func processHTTP() {
        guard let endIdx = findHeaderEnd() else {
            if buffer.count > 16384 {
                sendHTTPError(431, "Request Header Fields Too Large")
            }
            return
        }
        let headBytes = Array(buffer[0..<endIdx])
        buffer.removeFirst(endIdx)
        guard let headStr = String(bytes: headBytes, encoding: .isoLatin1) else {
            sendHTTPError(400, "Bad Request")
            return
        }
        let lines = headStr.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { sendHTTPError(400, "Bad Request"); return }
        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/") else {
            sendHTTPError(400, "Bad Request")
            return
        }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])

        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers.append((name, val))
        }

        if target.hasPrefix("/") {
            handleControl(method: method, target: target)
            return
        }

        if !auth.isLoggedIn(clientIP) {
            let pa = headers.first(where: { $0.0.lowercased() == "proxy-authorization" })?.1
            if !auth.checkBasic(header: pa) {
                onRefused()
                let resp = "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"autotether\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                sendClientAndClose(Data(resp.utf8))
                return
            }
        }

        if method == "CONNECT" {
            guard let (host, port) = parseHostPort(target, defaultPort: nil) else {
                sendHTTPError(400, "Bad Request")
                return
            }
            isHttpConnect = true
            connectUpstream(host: host, port: port)
            return
        }

        guard target.lowercased().hasPrefix("http://") else {
            sendHTTPError(400, "Bad Request")
            return
        }
        let afterScheme = String(target.dropFirst(7))
        let authority: String
        let path: String
        if let slash = afterScheme.firstIndex(of: "/") {
            authority = String(afterScheme[..<slash])
            path = String(afterScheme[slash...])
        } else {
            authority = afterScheme
            path = "/"
        }
        guard let (host, port) = parseHostPort(authority, defaultPort: 80) else {
            sendHTTPError(400, "Bad Request")
            return
        }

        var rebuilt = "\(method) \(path) \(version)\r\n"
        var hasHost = false
        for (k, v) in headers {
            let low = k.lowercased()
            if low.hasPrefix("proxy-") || low == "connection" || low == "keep-alive" { continue }
            if low == "host" { hasHost = true }
            rebuilt += "\(k): \(v)\r\n"
        }
        if !hasHost { rebuilt += "Host: \(authority)\r\n" }
        rebuilt += "Connection: close\r\n\r\n"
        var forward = Data(rebuilt.utf8)
        if !buffer.isEmpty {
            forward.append(contentsOf: buffer)
            buffer.removeAll()
        }
        pendingForwardPayload = forward
        connectUpstream(host: host, port: port)
    }

    private func handleControl(method: String, target: String) {
        guard method == "GET" else {
            sendHTTPError(405, "Method Not Allowed")
            return
        }
        let path: String
        var params: [String: String] = [:]
        if let qIdx = target.firstIndex(of: "?") {
            path = String(target[..<qIdx])
            let query = String(target[target.index(after: qIdx)...])
            for kv in query.split(separator: "&") {
                if let eq = kv.firstIndex(of: "=") {
                    let k = String(kv[..<eq])
                    let v = String(kv[kv.index(after: eq)...]).removingPercentEncoding ?? String(kv[kv.index(after: eq)...])
                    params[k] = v
                }
            }
        } else {
            path = target
        }

        if path == "/autotether/hello" {
            let cn = params["cn"]
            var json = "{\"app\":\"autotether\",\"proto\":2,\"port\":\(ProxyServer.proxyPort)"
            json += ",\"paired\":\(auth.isPaired)"
            json += ",\"pairing\":\(auth.isPairingOpen())"
            json += ",\"internet\":\(isCellularAvailable())"
            json += ",\"loggedIn\":\(auth.isLoggedIn(clientIP))"
            json += ",\"you\":\"\(clientIP)\""
            if let cn = cn, Codes.isHex(cn, minLen: 16, maxLen: 128), auth.isPaired {
                let sn = auth.newNonce()
                if let proof = auth.phoneProof(cn: cn, sn: sn) {
                    json += ",\"sn\":\"\(sn)\",\"proof\":\"\(proof)\""
                }
            }
            json += "}\n"
            sendJSON(200, "OK", json)
        } else if path == "/autotether/login" {
            let ok = auth.login(cn: params["cn"], sn: params["sn"], mac: params["mac"], fromIP: clientIP)
            if ok {
                onLog("Car logged in from \(clientIP)")
                onCarLogin()
            } else {
                onRefused()
            }
            sendJSON(ok ? 200 : 403, ok ? "OK" : "Forbidden", "{\"ok\":\(ok)}\n")
        } else if path == "/autotether/pair", let share = params["share"] {
            if let r = auth.pairStart(carShare: share) {
                onLog("Pairing: car sent share from \(clientIP)")
                sendJSON(200, "OK", "{\"ok\":true,\"id\":\"\(r.id)\",\"share\":\"\(r.share)\",\"confirm\":\"\(r.confirm)\"}\n")
            } else {
                onRefused()
                onLog("Pairing: refused share from \(clientIP)")
                sendJSON(403, "Forbidden", "{\"ok\":false}\n")
            }
        } else if path == "/autotether/pair", let confirm = params["confirm"] {
            let ok = auth.pairFinish(id: params["id"], confirm: confirm)
            if ok {
                onLog("Pairing complete! Key confirmed by car.")
            } else {
                onRefused()
                onLog("Pairing failed: confirmation mismatch.")
            }
            sendJSON(ok ? 200 : 403, ok ? "OK" : "Forbidden", "{\"ok\":\(ok)}\n")
        } else {
            sendHTTPError(404, "Not Found")
        }
    }

    // MARK: - Outbound Cellular Connection

    private func connectUpstream(host: String, port: UInt16) {
        guard isCellularAvailable() else {
            failUpstream(reason: "no internet")
            return
        }
        if isDestinationBlocked(host) {
            failUpstream(reason: "not allowed")
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            failUpstream(reason: "connect failed")
            return
        }

        targetDomain = TelemetryBlocker.normalizeDomain(host)
        state = .connecting
        lastActivity = Date()
        let params = NWParameters.tcp
        // CRITICAL: Force outbound proxy traffic & DNS over cellular even while joined to CarPlay Wi-Fi!
        params.requiredInterfaceType = .cellular

        let nwHost = NWEndpoint.Host(host)
        let conn = NWConnection(host: nwHost, port: nwPort, using: params)
        remote = conn

        conn.stateUpdateHandler = { [weak self] st in
            guard let self = self, self.state != .closed else { return }
            switch st {
            case .ready:
                self.onUpstreamConnected()
            case .failed:
                if self.state == .connecting {
                    self.failUpstream(reason: "connect failed")
                } else {
                    self.close()
                }
            case .cancelled:
                self.close()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func onUpstreamConnected() {
        guard state == .connecting else { return }
        state = .relaying
        lastActivity = Date()
        if proto == .socks5 {
            sendClient(socksReplyBytes(rep: 0))
        } else if isHttpConnect {
            sendClient(Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8))
        }
        if let payload = pendingForwardPayload {
            pendingForwardPayload = nil
            onBytes(Int64(payload.count), 0, targetDomain)
            remote?.send(content: payload, completion: .contentProcessed { [weak self] err in
                if err != nil { self?.close() }
            })
        }
        if !buffer.isEmpty {
            let leftover = Data(buffer)
            buffer.removeAll()
            onBytes(Int64(leftover.count), 0, targetDomain)
            remote?.send(content: leftover, completion: .contentProcessed { [weak self] err in
                if err != nil { self?.close() }
            })
        }
        receiveClientData()
        receiveRemoteData()
    }

    private func receiveRemoteData() {
        guard state == .relaying, let remote = remote else { return }
        remote.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isComplete, error in
            guard let self = self, self.state == .relaying else { return }
            self.lastActivity = Date()
            if let data = data, !data.isEmpty {
                self.onBytes(0, Int64(data.count), self.targetDomain)
                self.client.send(content: data, completion: .contentProcessed { [weak self] sendErr in
                    if sendErr != nil { self?.close(); return }
                    if isComplete {
                        self?.close()
                    } else {
                        self?.receiveRemoteData()
                    }
                })
                return
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.receiveRemoteData()
            }
        }
    }

    private func failUpstream(reason: String) {
        if proto == .socks5 {
            let rep: UInt8 = reason == "no internet" ? 3 : (reason == "not allowed" ? 2 : 5)
            sendClientAndClose(socksReplyBytes(rep: rep))
        } else if reason == "no internet" {
            sendHTTPError(503, "Service Unavailable")
        } else if reason == "not allowed" {
            sendHTTPError(403, "Forbidden")
        } else {
            sendHTTPError(502, "Bad Gateway")
        }
    }

    private func sendJSON(_ code: Int, _ status: String, _ body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(code) \(status)\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(bodyData)
        sendClientAndClose(full)
    }

    private func sendHTTPError(_ code: Int, _ status: String) {
        let body = "\(code) \(status)\n"
        let resp = "HTTP/1.1 \(code) \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n\(body)"
        sendClientAndClose(Data(resp.utf8))
    }

    private func sendClient(_ data: Data) {
        client.send(content: data, completion: .contentProcessed { [weak self] err in
            if err != nil { self?.close() }
        })
    }

    private func sendClientAndClose(_ data: Data) {
        guard state != .closed && state != .closing else { return }
        state = .closing
        lastActivity = Date()
        // Send with .finalMessage + isComplete so the kernel transmits a graceful TCP FIN
        // instead of an immediate TCP RST when cancel() runs.
        client.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.close()
            }
        })
    }

    private func parseHostPort(_ raw: String, defaultPort: UInt16?) -> (String, UInt16)? {
        if raw.hasPrefix("[") {
            guard let close = raw.firstIndex(of: "]") else { return nil }
            let host = String(raw[raw.index(after: raw.startIndex)..<close])
            let rest = raw[raw.index(after: close)...]
            if rest.isEmpty, let def = defaultPort { return (host, def) }
            guard rest.hasPrefix(":"), let p = UInt16(rest.dropFirst()), p > 0 else { return nil }
            return (host, p)
        }
        if let colon = raw.lastIndex(of: ":"), raw.firstIndex(of: ":") == colon {
            let host = String(raw[..<colon])
            guard !host.isEmpty, let p = UInt16(raw[raw.index(after: colon)...]), p > 0 else { return nil }
            return (host, p)
        }
        guard !raw.isEmpty, let def = defaultPort else { return nil }
        return (raw, def)
    }
}
