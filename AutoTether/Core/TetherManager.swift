import Foundation
import SwiftUI
import UIKit

final class TetherManager: ObservableObject {
    static let shared = TetherManager()

    private static let keyStorageKey = "autotether_pairing_key_v2"

    let auth: Auth
    let proxy: ProxyServer
    let keepAlive = BackgroundKeepAlive()

    @Published var isPaired: Bool = false
    @Published var pairingDigits: String? = nil
    @Published var pairingUntil: Date = .distantPast
    @Published var pairingTriesLeft: Int = 0
    @Published var pairingStatus: String = ""
    @Published var keepAwakeWhileOpen: Bool = true {
        didSet { UIApplication.shared.isIdleTimerDisabled = keepAwakeWhileOpen && proxy.isRunning }
    }

    private init() {
        let savedKey = UserDefaults.standard.string(forKey: TetherManager.keyStorageKey)
        self.auth = Auth(code: savedKey)
        self.proxy = ProxyServer(auth: auth)
        self.isPaired = auth.isPaired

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

    func startSharing() {
        proxy.start()
        if keepAwakeWhileOpen {
            UIApplication.shared.isIdleTimerDisabled = true
        }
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
