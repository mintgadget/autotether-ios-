import Foundation
import CryptoKit

/// Wire-compatible Swift port of dev.autotether.phone.Pake (Protocol v2).
/// SPAKE2 over RFC 3526 Group 14 (2048-bit MODP safe prime) with SHA-256 and HMAC-SHA256.
final class Pake {
    static let pHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" +
        "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" +
        "83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B" +
        "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510" +
        "15728E5A8AACAA68FFFFFFFFFFFFFFFF"

    static let P = BigUInt(hexString: pHex)!
    static let Q = P.shiftedRightOne()
    static let G = BigUInt(2)
    static let M = element("autotether/2 pake M")
    static let N = element("autotether/2 pake N")

    static let byteCount = 256
    static let digitsLength = 6
    static let idCar = Data("autotether car".utf8)
    static let idPhone = Data("autotether phone".utf8)

    struct Result {
        let key: String
        let mine: String
        let theirs: String

        func confirms(_ got: String?) -> Bool {
            guard let got = got else { return false }
            return Codes.sameSecret(theirs, got.lowercased())
        }
    }

    private let isCar: Bool
    private let w: BigUInt
    private let x: BigUInt
    private let shareValue: BigUInt

    init(isCar: Bool, digits: String) {
        precondition(Pake.isDigits(digits), "digits must be 6 numeric characters")
        self.isCar = isCar
        let wHash = Pake.sha256(Data("autotether/2 pake w \(digits)".utf8))
        self.w = BigUInt(bigEndianData: wHash).modulo(Pake.Q)
        self.x = Pake.randomSecret()
        let blind = (isCar ? Pake.M : Pake.N).modPow(self.w, Pake.P)
        self.shareValue = (Pake.G.modPow(self.x, Pake.P) * blind).modulo(Pake.P)
    }

    init(isCar: Bool, digits: String, fixedSecret: BigUInt) {
        precondition(Pake.isDigits(digits), "digits must be 6 numeric characters")
        self.isCar = isCar
        let wHash = Pake.sha256(Data("autotether/2 pake w \(digits)".utf8))
        self.w = BigUInt(bigEndianData: wHash).modulo(Pake.Q)
        self.x = fixedSecret
        let blind = (isCar ? Pake.M : Pake.N).modPow(self.w, Pake.P)
        self.shareValue = (Pake.G.modPow(self.x, Pake.P) * blind).modulo(Pake.P)
    }

    static func isDigits(_ s: String?) -> Bool {
        guard let s = s, s.count == digitsLength else { return false }
        return s.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    static func newDigits() -> String {
        let n = Int.random(in: 0..<1_000_000)
        return String(format: "%06d", n)
    }

    var shareHex: String {
        Codes.hex(shareValue.toBigEndianData(byteCount: Pake.byteCount))
    }

    func finish(theirsHex: String?) -> Result? {
        guard let hexStr = theirsHex,
              hexStr.count == 2 * Pake.byteCount,
              Codes.isHex(hexStr.lowercased(), minLen: 2 * Pake.byteCount, maxLen: 2 * Pake.byteCount),
              let other = BigUInt(hexString: hexStr) else {
            return nil
        }
        let pMinusOne = Pake.P - BigUInt.one
        guard other > BigUInt.one,
              other < pMinusOne,
              other.modPow(Pake.Q, Pake.P).isOne else {
            return nil
        }

        let unblind = (isCar ? Pake.N : Pake.M).modPow(w, Pake.P).modInversePrime(Pake.P)
        let k = (other * unblind).modulo(Pake.P).modPow(x, Pake.P)
        let t = isCar ? shareValue : other
        let s = isCar ? other : shareValue

        let tt = Pake.concat([
            Pake.idCar,
            Pake.idPhone,
            t.toBigEndianData(byteCount: Pake.byteCount),
            s.toBigEndianData(byteCount: Pake.byteCount),
            k.toBigEndianData(byteCount: Pake.byteCount),
            w.toBigEndianData(byteCount: Pake.byteCount)
        ])

        let h = Pake.sha256(tt)
        let key = Pake.hmac(key: h, message: Data("autotether/2 key".utf8))
        let caKey = Pake.hmac(key: h, message: Data("autotether/2 confirm car".utf8))
        let cbKey = Pake.hmac(key: h, message: Data("autotether/2 confirm phone".utf8))
        let ca = Pake.hmac(key: caKey, message: tt)
        let cb = Pake.hmac(key: cbKey, message: tt)

        return Result(
            key: Codes.hex(key),
            mine: Codes.hex(isCar ? ca : cb),
            theirs: Codes.hex(isCar ? cb : ca)
        )
    }

    private static func randomSecret() -> BigUInt {
        while true {
            var bytes = [UInt8](repeating: 0, count: 256)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            precondition(status == errSecSuccess)
            bytes[0] &= 0x7F // keep within Q's 2047-bit range
            let candidate = BigUInt(bigEndianData: Data(bytes))
            if !candidate.isZero && candidate < Q {
                return candidate
            }
        }
    }

    private static func element(_ seed: String) -> BigUInt {
        var wide = Data()
        wide.reserveCapacity(9 * 32)
        for i in 0..<9 {
            wide.append(sha256(Data("\(seed) \(i)".utf8)))
        }
        let e = BigUInt(bigEndianData: wide).modulo(P)
        return (e * e).modulo(P)
    }

    private static func concat(_ parts: [Data]) -> Data {
        var out = Data()
        for part in parts {
            var len = UInt64(part.count).littleEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(part)
        }
        return out
    }

    private static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    private static func hmac(key: Data, message: Data) -> Data {
        let sk = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: sk)
        return Data(mac)
    }
}
