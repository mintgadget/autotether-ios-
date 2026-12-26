import Foundation
import CryptoKit

enum Codes {
    static let keyLength = 64

    static func normalize(_ key: String?) -> String {
        guard let key = key else { return "" }
        return key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func isKey(_ key: String?) -> Bool {
        guard let key = key else { return false }
        return isHex(key, minLen: keyLength, maxLen: keyLength)
    }

    static func sameSecret(_ a: String?, _ b: String?) -> Bool {
        guard let a = a, let b = b else { return false }
        let ha = Data(SHA256.hash(data: Data(a.utf8)))
        let hb = Data(SHA256.hash(data: Data(b.utf8)))
        var diff: UInt8 = 0
        for i in 0..<ha.count {
            diff |= ha[i] ^ hb[i]
        }
        return diff == 0
    }

    static func hmacHex(code: String, message: String) -> String {
        let key = SymmetricKey(data: Data(code.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return hex(Data(mac))
    }

    static func hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for b in data {
            out.append(digits[Int((b >> 4) & 0x0F)])
            out.append(digits[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func randomHex(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess)
        return hex(Data(bytes))
    }

    static func isHex(_ s: String?, minLen: Int, maxLen: Int) -> Bool {
        guard let s = s, s.count >= minLen, s.count <= maxLen else { return false }
        return s.utf8.allSatisfy { c in
            (c >= 48 && c <= 57) || (c >= 97 && c <= 102)
        }
    }
}
