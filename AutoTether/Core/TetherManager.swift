import Foundation
import SwiftUI
import UIKit

final class TetherManager: ObservableObject {
    static let shared = TetherManager()

    private static let keyStorageKey = "autotether_pairing_key_v2"
    private static let autoStartKey = "autotether_auto_start_v1"
    private static let autoKeepAliveKey = "autotether_auto_keepalive_v1"
    private static let autoStopEnabledKey = "autotether_auto_stop_enabled_v1"
    private static let autoStopMinutesKey = "autotether_auto_stop_minutes_v1"
    private static let tripBytesUpKey = "autotether_trip_bytes_up_v1"
    private static let tripBytesDownKey = "autotether_trip_bytes_down_v1"
    private static let dataCapGBKey = "autotether_data_cap_gb_v1"
    private static let blockTelemetryKey = "autotether_block_telemetry_v1"

    let auth: Auth
    let proxy: ProxyServer
    let keepAlive = BackgroundKeepAlive()

    @Published var isPaired: Bool = false
    @Published var pairingDigits: String? = nil
    @Published var pairingUntil: Date = .distantPast
    @Published var pairingTriesLeft: Int = 0
    @Published var pairingStatus: String = ""
    @Published var autoStartOnLaunch: Bool {
        didSet { UserDefaults.standard.set(autoStartOnLaunch, forKey: TetherManager.autoStartKey) }
    }
    @Published var keepAwakeWhileOpen: Bool = true {
        didSet { UIApplication.shared.isIdleTimerDisabled = keepAwakeWhileOpen && proxy.isRunning }
    }

    // Smart Auto-Stop on Car Wi-Fi loss
    @Published var autoStopEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoStopEnabled, forKey: TetherManager.autoStopEnabledKey)
            if !autoStopEnabled { cancelAutoStopTimer() }
        }
    }
    @Published var autoStopMinutes: Int {
        didSet {
            UserDefaults.standard.set(autoStopMinutes, forKey: TetherManager.autoStopMinutesKey)
            if autoStopRemainingSeconds != nil {
                startAutoStopTimer()
            }
        }
    }
    @Published var autoStopRemainingSeconds: Int? = nil

    // Trip Data Meter & Cap
    @Published var tripBytesUp: Int64
    @Published var tripBytesDown: Int64
    @Published var dataCapGB: Double {
        didSet { UserDefaults.standard.set(dataCapGB, forKey: TetherManager.dataCapGBKey) }
    }

    // Telemetry & Ad Blocker
    @Published var blockTelemetryAds: Bool {
        didSet {
            UserDefaults.standard.set(blockTelemetryAds, forKey: TetherManager.blockTelemetryKey)
            proxy.setBlockTelemetryAds(blockTelemetryAds)
        }
    }

    var tripTotalBytes: Int64 { tripBytesUp + tripBytesDown }
    var dataCapBytes: Int64 { dataCapGB <= 0 ? 0 : Int64(dataCapGB * 1_073_741_824.0) }
    var tripUsageFraction: Double {
        guard dataCapBytes > 0 else { return 0 }
        return min(1.0, Double(tripTotalBytes) / Double(dataCapBytes))
    }

    private var carConnectedThisSession = false
    private var autoStopTimer: Timer?
    private var lastTripPersistTime = Date.distantPast
    private var capTriggeredThisSession = false

    private init() {
        let defaults = UserDefaults.standard
        let savedKey = defaults.string(forKey: TetherManager.keyStorageKey)
        self.auth = Auth(code: savedKey)
        self.proxy = ProxyServer(auth: auth)
        self.isPaired = auth.isPaired

        self.autoStartOnLaunch = defaults.object(forKey: TetherManager.autoStartKey) == nil
            ? true : defaults.bool(forKey: TetherManager.autoStartKey)
        self.autoStopEnabled = defaults.object(forKey: TetherManager.autoStopEnabledKey) == nil
            ? true : defaults.bool(forKey: TetherManager.autoStopEnabledKey)
        let savedMinutes = defaults.integer(forKey: TetherManager.autoStopMinutesKey)
        self.autoStopMinutes = savedMinutes > 0 ? savedMinutes : 3
        self.tripBytesUp = Int64(defaults.double(forKey: TetherManager.tripBytesUpKey))
        self.tripBytesDown = Int64(defaults.double(forKey: TetherManager.tripBytesDownKey))
        self.dataCapGB = defaults.object(forKey: TetherManager.dataCapGBKey) == nil
            ? 2.0 : defaults.double(forKey: TetherManager.dataCapGBKey)
        let blockAds = defaults.object(forKey: TetherManager.blockTelemetryKey) == nil
            ? true : defaults.bool(forKey: TetherManager.blockTelemetryKey)
        self.blockTelemetryAds = blockAds
        self.proxy.setBlockTelemetryAds(blockAds)

        auth.onPairingChanged = { [weak self] digits, until, tries, status in
            DispatchQueue.main.async {
                self?.pairingDigits = digits
                self?.pairingUntil = until
                self?.pairingTriesLeft = tries
                self?.pairingStatus = status
            }
        }
        auth.onPaired = { [weak self] key in
            UserDefaults.standard.set(key, forKey: TetherManager.keyStorageKey)
            DispatchQueue.main.async {
                self?.isPaired = true
                self?.proxy.sendAnnounceNow()
            }
        }

        proxy.onTrafficDelta = { [weak self] deltaUp, deltaDown in
            self?.recordTrafficDelta(up: deltaUp, down: deltaDown)
        }
        proxy.onCarLoggedIn = { [weak self] in
            self?.handleCarLoggedIn()
        }
        proxy.onWiFiStatusChanged = { [weak self] connected in
            self?.handleWiFiStatusChanged(connected)
        }
    }

    func autoStartIfNeeded() {
        guard isPaired && autoStartOnLaunch && !proxy.isRunning else { return }
        startSharing()
    }

    func startSharing(enableKeepAlive: Bool? = nil) {
        if dataCapBytes > 0 && tripTotalBytes >= dataCapBytes {
            proxy.log("Trip data cap reached (\(formatCapGB())). Reset Trip Usage or raise cap to resume.")
            return
        }
        capTriggeredThisSession = false
        carConnectedThisSession = false
        cancelAutoStopTimer()
        proxy.setBlockTelemetryAds(blockTelemetryAds)
        proxy.start()
        let shouldKeepAlive: Bool
        if let explicit = enableKeepAlive {
            shouldKeepAlive = explicit
        } else if UserDefaults.standard.object(forKey: TetherManager.autoKeepAliveKey) == nil {
            shouldKeepAlive = true
        } else {
            shouldKeepAlive = UserDefaults.standard.bool(forKey: TetherManager.autoKeepAliveKey)
        }
        if shouldKeepAlive {
            keepAlive.setEnabled(true)
        }
        if keepAwakeWhileOpen {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    func setKeepAlivePreference(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: TetherManager.autoKeepAliveKey)
        keepAlive.setEnabled(enabled)
    }

    func stopSharing() {
        cancelAutoStopTimer()
        carConnectedThisSession = false
        persistTripUsage(force: true)
        proxy.stop()
        keepAlive.setEnabled(false)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func resetTripUsage() {
        tripBytesUp = 0
        tripBytesDown = 0
        capTriggeredThisSession = false
        persistTripUsage(force: true)
        proxy.log("Trip data usage reset.")
    }

    func startPairing() {
        if !proxy.isRunning {
            startSharing()
        }
        _ = auth.openPairing()
        proxy.log("Pairing window open (5 min, 3 tries). Enter the 6 digits on the car.")
    }

    func cancelPairing() {
        auth.closePairing()
    }

    func unpair() {
        auth.setCode(nil)
        UserDefaults.standard.removeObject(forKey: TetherManager.keyStorageKey)
        isPaired = false
        proxy.log("Unpaired from car.")
    }

    // MARK: - Data Meter & Smart Auto-Stop

    private func recordTrafficDelta(up: Int64, down: Int64) {
        tripBytesUp += max(0, up)
        tripBytesDown += max(0, down)
        persistTripUsage(force: false)

        if dataCapBytes > 0 && tripTotalBytes >= dataCapBytes && !capTriggeredThisSession && proxy.isRunning {
            capTriggeredThisSession = true
            proxy.log("Trip data cap reached (\(formatCapGB())). Auto-stopping sharing.")
            stopSharing()
        }
    }

    private func persistTripUsage(force: Bool) {
        let now = Date()
        if !force && now.timeIntervalSince(lastTripPersistTime) < 15 { return }
        lastTripPersistTime = now
        let defaults = UserDefaults.standard
        defaults.set(Double(tripBytesUp), forKey: TetherManager.tripBytesUpKey)
        defaults.set(Double(tripBytesDown), forKey: TetherManager.tripBytesDownKey)
    }

    private func handleCarLoggedIn() {
        carConnectedThisSession = true
        cancelAutoStopTimer()
    }

    private func handleWiFiStatusChanged(_ connected: Bool) {
        guard proxy.isRunning, autoStopEnabled, carConnectedThisSession else { return }
        if connected {
            cancelAutoStopTimer()
        } else if autoStopTimer == nil {
            startAutoStopTimer()
        }
    }

    private func startAutoStopTimer() {
        cancelAutoStopTimer()
        let total = max(1, autoStopMinutes) * 60
        autoStopRemainingSeconds = total
        proxy.log("Car Wi-Fi lost. Auto-stopping in \(autoStopMinutes) min unless reconnected.")
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard let rem = self.autoStopRemainingSeconds else {
                self.cancelAutoStopTimer()
                return
            }
            if rem <= 1 {
                self.proxy.log("Auto-stopped after \(self.autoStopMinutes) min without car Wi-Fi.")
                self.stopSharing()
            } else {
                self.autoStopRemainingSeconds = rem - 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        autoStopTimer = timer
    }

    private func cancelAutoStopTimer() {
        autoStopTimer?.invalidate()
        autoStopTimer = nil
        autoStopRemainingSeconds = nil
    }

    private func formatCapGB() -> String {
        dataCapGB.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f GB", dataCapGB)
            : String(format: "%.1f GB", dataCapGB)
    }
}
