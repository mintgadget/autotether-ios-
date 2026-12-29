import Foundation
import SwiftUI
import UIKit

final class TetherManager: ObservableObject {
    static let shared = TetherManager()

    private static let keyStorageKey = "autotether_pairing_key_v2"
    private static let autoStartKey = "autotether_auto_start_v1"
    private static let autoKeepAliveKey = "autotether_auto_keepalive_v1"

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

    private init() {
        let savedKey = UserDefaults.standard.string(forKey: TetherManager.keyStorageKey)
        self.auth = Auth(code: savedKey)
        self.proxy = ProxyServer(auth: auth)
        self.isPaired = auth.isPaired
        if UserDefaults.standard.object(forKey: TetherManager.autoStartKey) == nil {
            self.autoStartOnLaunch = true
        } else {
            self.autoStartOnLaunch = UserDefaults.standard.bool(forKey: TetherManager.autoStartKey)
        }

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
    }

    func autoStartIfNeeded() {
        guard isPaired && autoStartOnLaunch && !proxy.isRunning else { return }
        startSharing()
    }

    func startSharing(enableKeepAlive: Bool? = nil) {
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
        proxy.stop()
        keepAlive.setEnabled(false)
        UIApplication.shared.isIdleTimerDisabled = false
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
}
