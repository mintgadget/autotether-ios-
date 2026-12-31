import SwiftUI

struct ContentView: View {
    @ObservedObject var manager = TetherManager.shared
    @ObservedObject var proxy = TetherManager.shared.proxy
    @ObservedObject var keepAlive = TetherManager.shared.keepAlive

    var body: some View {
        NavigationStack {
            List {
                statusSection
                pairingSection
                carPlaySection
                logSection
            }
            .navigationTitle("AutoTether")
        }
    }

    private var statusSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(proxy.isRunning ? "Sharing Active" : "Stopped")
                        .font(.headline)
                        .foregroundStyle(proxy.isRunning ? .green : .secondary)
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
                HStack {
                    statTile("Active", "\(proxy.activeConnections)")
                    Spacer()
                    statTile("Total", "\(proxy.totalConnections)")
                    Spacer()
                    statTile("Up", formatBytes(proxy.bytesUp))
                    Spacer()
                    statTile("Down", formatBytes(proxy.bytesDown))
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Proxy Status")
        }
    }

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
            Text("AutoTether v1.2.1 • For hands-free startup before CarPlay links up, create an iOS Shortcuts Automation: When Bluetooth Connects to your car → Start AutoTether (Run Immediately). Keep Location set to Always.")
        }
    }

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
}
