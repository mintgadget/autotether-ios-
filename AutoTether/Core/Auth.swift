import Foundation

/// Wire-compatible port of dev.autotether.phone.Auth (Protocol v2).
/// Handles SPAKE2 6-digit pairing, challenge-response login, SOCKS5/HTTP Basic auth, and UDP announce signing.
final class Auth {
    static let user = "autotether"
    static let maxFailures = 10
    static let lockoutSeconds: TimeInterval = 60
    static let nonceSeconds: TimeInterval = 60
    static let maxNonces = 16
    static let pairWindowSeconds: TimeInterval = 5 * 60
    static let pairStepSeconds: TimeInterval = 30
    static let pairMaxTries = 3

    private let lock = NSLock()
    private var code: String?
    private var loggedInIPs: Set<String> = []
    private var nonces: [(String, Date)] = []
    private var failures = 0
    private var lockedUntil: Date = .distantPast

    private var pairDigitsValue: String?
    private var pairId: String?
    private var pairUntilDate: Date = .distantPast
    private var pendingUntilDate: Date = .distantPast
    private var pairTries = 0
    private var pendingResult: Pake.Result?
    private var pairLastStatus = ""

    var onPairingChanged: ((_ digits: String?, _ until: Date, _ triesLeft: Int, _ lastStatus: String) -> Void)?
    var onPaired: ((_ key: String) -> Void)?

    init(code: String? = nil) {
        setCode(code)
    }

    func setCode(_ newKey: String?) {
        lock.lock()
        let norm = Codes.normalize(newKey)
        code = Codes.isKey(norm) ? norm : nil
        resetLocked()
        lock.unlock()
    }

    var isPaired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return code != nil
    }

    var currentKey: String? {
        lock.lock()
        defer { lock.unlock() }
        return code
    }

    func reset() {
        lock.lock()
        resetLocked()
        lock.unlock()
    }

    private func resetLocked() {
        loggedInIPs.removeAll()
        nonces.removeAll()
        failures = 0
        lockedUntil = .distantPast
    }

    func isLoggedIn(_ ip: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return loggedInIPs.contains(ip)
    }

    private func isLockedOutLocked() -> Bool {
        Date() < lockedUntil
    }

    private func recordFailureLocked() {
        failures += 1
        if failures >= Auth.maxFailures {
            lockedUntil = Date().addingTimeInterval(Auth.lockoutSeconds)
            failures = 0
        }
    }

    func checkUserPass(user: String, pass: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let c = code, !isLockedOutLocked() else { return false }
        let ok = Codes.sameSecret(Auth.user, user) && Codes.sameSecret(c, Codes.normalize(pass))
        if !ok { recordFailureLocked() }
        return ok
    }

    func checkBasic(header: String?) -> Bool {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 6,
              raw.prefix(6).lowercased() == "basic " else {
            lock.lock(); recordFailureLocked(); lock.unlock()
            return false
        }
        let b64 = String(raw.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: b64),
              let decoded = String(data: data, encoding: .utf8),
              let colon = decoded.firstIndex(of: ":") else {
            lock.lock(); recordFailureLocked(); lock.unlock()
            return false
        }
        let u = String(decoded[..<colon])
        let p = String(decoded[decoded.index(after: colon)...])
        return checkUserPass(user: u, pass: p)
    }

    // MARK: - Challenge & Login

    func newNonce() -> String {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        nonces.removeAll { $0.1 < now }
        while nonces.count >= Auth.maxNonces {
            nonces.removeFirst()
        }
        let sn = Codes.randomHex(bytes: 16)
        nonces.append((sn, now.addingTimeInterval(Auth.nonceSeconds)))
        return sn
    }

    func phoneProof(cn: String, sn: String) -> String? {
        lock.lock()
        let c = code
        lock.unlock()
        guard let c = c else { return nil }
        return Codes.hmacHex(code: c, message: "autotether/2 phone \(cn) \(sn)")
    }

    func login(cn: String?, sn: String?, mac: String?, fromIP: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let c = code, !isLockedOutLocked() else { return false }
        guard let cn = cn, let sn = sn, let mac = mac,
              Codes.isHex(cn, minLen: 16, maxLen: 128),
              Codes.isHex(sn, minLen: 32, maxLen: 32),
              Codes.isHex(mac.lowercased(), minLen: 64, maxLen: 64) else {
            recordFailureLocked()
            return false
        }
        guard let idx = nonces.firstIndex(where: { $0.0 == sn }) else {
            recordFailureLocked()
            return false
        }
        let expiry = nonces.remove(at: idx).1
        if expiry < Date() {
            recordFailureLocked()
            return false
        }
        let expected = Codes.hmacHex(code: c, message: "autotether/2 car \(sn) \(cn)")
        let ok = Codes.sameSecret(expected, mac.lowercased())
        if !ok {
            recordFailureLocked()
            return false
        }
        loggedInIPs.insert(fromIP)
        return true
    }

    // MARK: - 6-Digit SPAKE2 Pairing

    @discardableResult
    func openPairing() -> String {
        lock.lock()
        let digits = Pake.newDigits()
        pairDigitsValue = digits
        pairUntilDate = Date().addingTimeInterval(Auth.pairWindowSeconds)
        pairTries = Auth.pairMaxTries
        pendingResult = nil
        pairId = nil
        pairLastStatus = ""
        let until = pairUntilDate
        let tries = pairTries
        let status = pairLastStatus
        let cb = onPairingChanged
        lock.unlock()
        cb?(digits, until, tries, status)
        return digits
    }

    func closePairing() {
        lock.lock()
        if pairDigitsValue == nil {
            lock.unlock()
            return
        }
        pairDigitsValue = nil
        pendingResult = nil
        pairId = nil
        let until = pairUntilDate
        let status = pairLastStatus
        let cb = onPairingChanged
        lock.unlock()
        cb?(nil, until, 0, status)
    }

    func isPairingOpen() -> Bool {
        lock.lock()
        let open = refreshPairingLocked()
        lock.unlock()
        return open
    }

    private func refreshPairingLocked() -> Bool {
        let now = Date()
        if pairLastStatus == "running" && now >= pendingUntilDate {
            pendingResult = nil
            pairLastStatus = pairDigitsValue == nil ? "used-up" : "wrong"
        }
        if pairDigitsValue != nil && now >= pairUntilDate {
            pairDigitsValue = nil
            pendingResult = nil
            pairLastStatus = "expired"
            let cb = onPairingChanged
            let until = pairUntilDate
            DispatchQueue.main.async { cb?(nil, until, 0, "expired") }
        }
        return pairDigitsValue != nil
    }

    func pairStart(carShare: String) -> (id: String, share: String, confirm: String)? {
        lock.lock()
        guard refreshPairingLocked(), let digits = pairDigitsValue else {
            lock.unlock()
            return nil
        }
        pairTries -= 1
        if pairTries <= 0 { pairDigitsValue = nil }
        pendingResult = nil
        pairLastStatus = "running"
        pendingUntilDate = Date().addingTimeInterval(Auth.pairStepSeconds)
        let dSnap = pairDigitsValue
        let uSnap = pairUntilDate
        let tSnap = pairTries
        let cb = onPairingChanged
        lock.unlock()
        cb?(dSnap, uSnap, tSnap, "running")

        let pake = Pake(isCar: false, digits: digits)
        guard let res = pake.finish(theirsHex: carShare) else {
            lock.lock()
            pairLastStatus = pairDigitsValue == nil ? "used-up" : "wrong"
            let s = pairLastStatus
            let d2 = pairDigitsValue
            let t2 = pairTries
            lock.unlock()
            cb?(d2, uSnap, t2, s)
            return nil
        }

        lock.lock()
        pendingResult = res
        let id = Codes.randomHex(bytes: 16)
        pairId = id
        pendingUntilDate = Date().addingTimeInterval(Auth.pairStepSeconds)
        lock.unlock()
        return (id, pake.shareHex, res.mine)
    }

    func pairFinish(id: String?, confirm: String?) -> Bool {
        lock.lock()
        let res = pendingResult
        let ok = res != nil && pairId != nil && Codes.sameSecret(pairId, id)
            && Date() < pendingUntilDate && (res?.confirms(confirm) ?? false)
        pendingResult = nil
        pairId = nil
        if !ok {
            if pairLastStatus != "paired" {
                pairLastStatus = pairDigitsValue == nil ? "used-up" : "wrong"
            }
            let d = pairDigitsValue
            let u = pairUntilDate
            let t = pairTries
            let s = pairLastStatus
            let cb = onPairingChanged
            lock.unlock()
            cb?(d, u, t, s)
            return false
        }
        pairDigitsValue = nil
        pairLastStatus = "paired"
        let newKey = res!.key
        code = newKey
        resetLocked()
        let u = pairUntilDate
        let cb = onPairingChanged
        let pairedCb = onPaired
        lock.unlock()

        pairedCb?(newKey)
        cb?(nil, u, 0, "paired")
        return true
    }

    func announcePayload(phoneIP: String, port: Int, timeMs: Int64) -> String? {
        lock.lock()
        let c = code
        lock.unlock()
        guard let c = c else { return nil }
        let body = "autotether/2 announce \(phoneIP) \(port) \(timeMs)"
        return "\(body) \(Codes.hmacHex(code: c, message: body))"
    }
}
