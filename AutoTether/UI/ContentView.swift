import SwiftUI
import Charts

struct ContentView: View {
    @ObservedObject var manager = TetherManager.shared
    @ObservedObject var proxy = TetherManager.shared.proxy
    @ObservedObject var keepAlive = TetherManager.shared.keepAlive

    private let capOptions: [Double] = [0, 0.5, 1.0, 2.0, 5.0, 10.0]
    private let stopMinuteOptions: [Int] = [1, 3, 5, 10]

    var body: some View {
        NavigationStack {
            List {
                statusSection
                dataAndPowerSection
                trafficAndBlockerSection
                pairingSection
                carPlaySection
                logSection
            }
            .navigationTitle("AutoTether")
        }
    }

    // MARK: - Proxy Status & Live Throughput

    private var statusSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(proxy.isRunning ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(proxy.isRunning ? "Sharing Active" : "Stopped")
                            .font(.headline)
                            .foregroundStyle(proxy.isRunning ? .green : .secondary)
                    }
                    Text("Wi-Fi: \(proxy.wifiIP):\(String(ProxyServer.proxyPort))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("Cellular: \(proxy.cellularAvailable ? "Ready" : "Unavailable")")
                        .font(.caption)
                        .foregroundStyle(proxy.cellularAvailable ? .green : .orange)
                }
                Spacer()
                Button(proxy.isRunning ? "Stop" : "Start") {
                    if proxy.isRunning {
                        manager.stopSharing()
                    } else {
                        manager.startSharing()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(proxy.isRunning ? .red : .blue)
            }
            .padding(.vertical, 4)

            if proxy.isRunning {
                VStack(spacing: 6) {
                    throughputChart
                    HStack {
                        Label("Up", systemImage: "arrow.up")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Spacer()
                        Label("Down", systemImage: "arrow.down")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                    }
                    Divider()
                    HStack {
                        statTile("Speed", formatSpeed(proxy.speedUpBps + proxy.speedDownBps))
                        Spacer()
                        statTile("Session", formatDuration(proxy.sessionElapsed))
                        Spacer()
                        statTile("Up", formatBytes(proxy.bytesUp))
                        Spacer()
                        statTile("Down", formatBytes(proxy.bytesDown))
                    }
                }
                .padding(.vertical, 2)
            }

            if let rem = manager.autoStopRemainingSeconds {
                HStack(spacing: 6) {
                    Image(systemName: "timer")
                        .foregroundStyle(.orange)
                    Text("Car Wi-Fi lost • stopping in \(formatCountdown(rem))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Proxy Status")
        }
    }

    private var throughputChart: some View {
        let samples = proxy.throughputHistory.isEmpty
            ? [ThroughputSample(id: 0, upBps: 0, downBps: 0), ThroughputSample(id: 1, upBps: 0, downBps: 0)]
            : proxy.throughputHistory

        return Chart {
            ForEach(samples) { s in
                AreaMark(
                    x: .value("Time", s.id),
                    y: .value("Down", s.downBps / 1024.0)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [.cyan.opacity(0.28), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Time", s.id),
                    y: .value("Down", s.downBps / 1024.0)
                )
                .foregroundStyle(.cyan)
                .lineStyle(StrokeStyle(lineWidth: 2))
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value("Time", s.id),
                    y: .value("Up", s.upBps / 1024.0)
                )
                .foregroundStyle(.green)
                .lineStyle(StrokeStyle(lineWidth: 1.75))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 68)
    }

    // MARK: - Data & Smart Power

    private var dataAndPowerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trip Usage")
                            .font(.subheadline.weight(.medium))
                        Text(tripSummaryText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(manager.dataCapBytes > 0 && manager.tripTotalBytes >= manager.dataCapBytes ? .red : .secondary)
                    }
                    Spacer()
                    Button("Reset") {
                        manager.resetTripUsage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if manager.dataCapBytes > 0 {
                    ProgressView(value: manager.tripUsageFraction)
                        .tint(manager.tripUsageFraction >= 0.9 ? .red : .blue)
                }
            }
            .padding(.vertical, 2)

            Picker("Data Cap", selection: $manager.dataCapGB) {
                ForEach(capOptions, id: \.self) { cap in
                    Text(cap == 0 ? "Off" : formatCap(cap)).tag(cap)
                }
            }

            Toggle("Auto-Stop on Car Wi-Fi Loss", isOn: $manager.autoStopEnabled)

            if manager.autoStopEnabled {
                Picker("Grace Period", selection: $manager.autoStopMinutes) {
                    ForEach(stopMinuteOptions, id: \.self) { mins in
                        Text("\(mins) min").tag(mins)
                    }
                }
            }
        } header: {
            Text("Data & Smart Power")
        }
    }

    // MARK: - Traffic & Blocker

    private var trafficAndBlockerSection: some View {
        Section {
            Toggle(isOn: $manager.blockTelemetryAds) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Block Telemetry & Ads")
                    if proxy.blockedRequests > 0 {
                        Text("\(proxy.blockedRequests) blocked this session")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !proxy.topDomains.isEmpty {
                ForEach(proxy.topDomains) { item in
                    HStack {
                        Text(item.domain)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                        Spacer()
                        Text(formatBytes(item.bytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Top domains will appear once the car starts using data.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Traffic & Blocker")
        }
    }

    // MARK: - Car Pairing

    private var pairingSection: some View {
        Section {
            if let digits = manager.pairingDigits {
                VStack(spacing: 8) {
                    Text("Enter this code in the car app:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("\(digits.prefix(3)) \(digits.suffix(3))")
                        .font(.system(size: 38, weight: .bold, design: .monospaced))
                        .tracking(4)
                    Text("Tries left: \(manager.pairingTriesLeft) • Same Wi-Fi required")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Cancel Pairing", role: .destructive) {
                        manager.cancelPairing()
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                HStack {
                    Label(
                        manager.isPaired ? "Paired with car" : "Not paired yet",
                        systemImage: manager.isPaired ? "checkmark.shield.fill" : "exclamationmark.shield"
                    )
                    .foregroundStyle(manager.isPaired ? .green : .orange)
                    Spacer()
                    Button(manager.isPaired ? "Re-pair" : "Pair") {
                        manager.startPairing()
                    }
                    .buttonStyle(.bordered)
                }

                if manager.isPaired {
                    Button("Send Announce to Car") {
                        proxy.sendAnnounceNow()
                    }
                    Button("Forget Car Pairing", role: .destructive) {
                        manager.unpair()
                    }
                }
            }
        } header: {
            Text("Car Pairing (Protocol v2)")
        } footer: {
            Text("Works with the Android AutoTether car app (v0.5.0+). Pair once over home Wi-Fi or the car's Wi-Fi.")
        }
    }

    // MARK: - Wireless CarPlay

    private var carPlaySection: some View {
        Section {
            Toggle("Auto-Start When Opened", isOn: $manager.autoStartOnLaunch)
            Toggle("Background Keep-Alive (Location)", isOn: Binding(
                get: { keepAlive.isEnabled },
                set: { manager.setKeepAlivePreference($0) }
            ))
            Toggle("Keep Screen Awake While Open", isOn: $manager.keepAwakeWhileOpen)
        } header: {
            Text("Wireless CarPlay")
        } footer: {
            Text("AutoTether v1.3 • For hands-free startup before CarPlay links up, create an iOS Shortcuts Automation: When Bluetooth Connects to your car → Start AutoTether (Run Immediately). Keep Location set to Always.")
        }
    }

    // MARK: - Activity Log

    private var logSection: some View {
        Section("Activity Log") {
            if proxy.logs.isEmpty {
                Text("No events yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(proxy.logs.suffix(20).reversed())) { entry in
                    Text(entry.text)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Helpers

    private var tripSummaryText: String {
        let used = formatBytes(manager.tripTotalBytes)
        if manager.dataCapBytes > 0 {
            return "\(used) / \(formatCap(manager.dataCapGB))"
        }
        return "\(used) • No cap"
    }

    private func statTile(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.monospacedDigit().bold())
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        return formatter.string(fromByteCount: bytes)
    }

    private func formatSpeed(_ bps: Double) -> String {
        if bps >= 1_048_576 {
            return String(format: "%.1f MB/s", bps / 1_048_576.0)
        }
        if bps >= 1024 {
            return String(format: "%.0f KB/s", bps / 1024.0)
        }
        return String(format: "%.0f B/s", max(0, bps))
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%dh %02dm", h, m)
        }
        return String(format: "%dm %02ds", m, s)
    }

    private func formatCountdown(_ seconds: Int) -> String {
        let m = max(0, seconds) / 60
        let s = max(0, seconds) % 60
        return String(format: "%d:%02d", m, s)
    }

    private func formatCap(_ gb: Double) -> String {
        gb.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f GB", gb)
            : String(format: "%.1f GB", gb)
    }
}
