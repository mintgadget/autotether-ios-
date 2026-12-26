import Foundation

/// Minimal, dependency-free unsigned big integer for 2048-bit MODP SPAKE2 arithmetic.
/// Stored as little-endian 64-bit limbs (limbs[0] is least significant).
struct BigUInt: Equatable, Comparable {
    var limbs: [UInt64]

    static let zero = BigUInt(limbs: [])
    static let one = BigUInt(limbs: [1])

    init(limbs: [UInt64]) {
        self.limbs = limbs
        self.normalize()
    }

    init(_ value: UInt64) {
        self.limbs = value == 0 ? [] : [value]
    }

    init(bigEndianData data: Data) {
        var bytes = [UInt8](data)
        while bytes.first == 0 { bytes.removeFirst() }
        if bytes.isEmpty {
            self.limbs = []
            return
        }
        var result: [UInt64] = []
        var idx = bytes.count
        while idx > 0 {
            let start = max(0, idx - 8)
            var word: UInt64 = 0
            for i in start..<idx {
                word = (word << 8) | UInt64(bytes[i])
            }
            result.append(word)
            idx = start
        }
        self.limbs = result
        self.normalize()
    }

    init?(hexString: String) {
        let s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let padded = s.count % 2 == 0 ? s : "0" + s
        var bytes = [UInt8]()
        bytes.reserveCapacity(padded.count / 2)
        var i = padded.startIndex
        while i < padded.endIndex {
            let next = padded.index(i, offsetBy: 2)
            guard let b = UInt8(padded[i..<next], radix: 16) else { return nil }
            bytes.append(b)
            i = next
        }
        self.init(bigEndianData: Data(bytes))
    }

    mutating func normalize() {
        while limbs.last == 0 { limbs.removeLast() }
    }

    var isZero: Bool { limbs.isEmpty }
    var isOne: Bool { limbs.count == 1 && limbs[0] == 1 }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 64 + (64 - top.leadingZeroBitCount)
    }

    func bit(at index: Int) -> Bool {
        let wordIndex = index / 64
        guard wordIndex < limbs.count else { return false }
        return ((limbs[wordIndex] >> (index % 64)) & 1) != 0
    }

    func shiftedRightOne() -> BigUInt {
        guard !limbs.isEmpty else { return .zero }
        var out = [UInt64](repeating: 0, count: limbs.count)
        var carry: UInt64 = 0
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let w = limbs[i]
            out[i] = (w >> 1) | (carry << 63)
            carry = w & 1
        }
        return BigUInt(limbs: out)
    }

    func shiftedLeftOne(addingBit bit: Bool) -> BigUInt {
        var out = [UInt64](repeating: 0, count: limbs.count)
        var carry: UInt64 = bit ? 1 : 0
        for i in 0..<limbs.count {
            let w = limbs[i]
            out[i] = (w << 1) | carry
            carry = w >> 63
        }
        if carry != 0 { out.append(carry) }
        return BigUInt(limbs: out)
    }

    func toBigEndianData(byteCount: Int) -> Data {
        var out = [UInt8](repeating: 0, count: byteCount)
        var pos = byteCount - 1
        for word in limbs {
            var w = word
            for _ in 0..<8 {
                if pos < 0 { break }
                out[pos] = UInt8(w & 0xFF)
                w >>= 8
                pos -= 1
            }
            if pos < 0 { break }
        }
        return Data(out)
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count
        }
        for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
            if lhs.limbs[i] != rhs.limbs[i] {
                return lhs.limbs[i] < rhs.limbs[i]
            }
        }
        return false
    }

    static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        precondition(lhs >= rhs, "BigUInt underflow")
        var out = lhs.limbs
        var borrow: UInt64 = 0
        for i in 0..<out.count {
            let r = i < rhs.limbs.count ? rhs.limbs[i] : 0
            let (d1, b1) = out[i].subtractingReportingOverflow(r)
            let (d2, b2) = d1.subtractingReportingOverflow(borrow)
            out[i] = d2
            borrow = (b1 || b2) ? 1 : 0
        }
        return BigUInt(limbs: out)
    }

    static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
        if lhs.isZero || rhs.isZero { return .zero }
        var out = [UInt64](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            let a = lhs.limbs[i]
            for j in 0..<rhs.limbs.count {
                let prod = a.multipliedFullWidth(by: rhs.limbs[j])
                let (s1, c1) = out[i + j].addingReportingOverflow(prod.low)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                out[i + j] = s2
                carry = prod.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
            out[i + rhs.limbs.count] &+= carry
        }
        return BigUInt(limbs: out)
    }

    func modulo(_ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "Division by zero")
        if self < modulus { return self }
        let mLimbs = modulus.limbs
        let mCount = mLimbs.count
        var rem = [UInt64](repeating: 0, count: mCount + 1)
        var rLen = 0
        let totalBits = self.bitWidth
        for bitIdx in stride(from: totalBits - 1, through: 0, by: -1) {
            var carry: UInt64 = ((self.limbs[bitIdx >> 6] >> (bitIdx & 63)) & 1)
            for j in 0..<rLen {
                let w = rem[j]
                rem[j] = (w << 1) | carry
                carry = w >> 63
            }
            if carry != 0 {
                rem[rLen] = carry
                rLen += 1
            }
            // Compare rem[0..<rLen] >= mLimbs[0..<mCount]
            var ge = false
            if rLen > mCount {
                ge = true
            } else if rLen == mCount {
                ge = true
                for j in stride(from: mCount - 1, through: 0, by: -1) {
                    if rem[j] != mLimbs[j] {
                        ge = rem[j] > mLimbs[j]
                        break
                    }
                }
            }
            if ge {
                var borrow: UInt64 = 0
                for j in 0..<rLen {
                    let sub = j < mCount ? mLimbs[j] : 0
                    let (d1, b1) = rem[j].subtractingReportingOverflow(sub)
                    let (d2, b2) = d1.subtractingReportingOverflow(borrow)
                    rem[j] = d2
                    borrow = (b1 || b2) ? 1 : 0
                }
                while rLen > 0 && rem[rLen - 1] == 0 { rLen -= 1 }
            }
        }
        return BigUInt(limbs: Array(rem[0..<rLen]))
    }

    func modPow(_ exponent: BigUInt, _ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero, "Modulus must be non-zero")
        if modulus.isOne { return .zero }
        var result = BigUInt.one
        var base = self.modulo(modulus)
        for i in 0..<exponent.bitWidth {
            if exponent.bit(at: i) {
                result = (result * base).modulo(modulus)
            }
            base = (base * base).modulo(modulus)
        }
        return result
    }

    /// Modular inverse for prime modulus using Fermat's Little Theorem: a^(p-2) mod p.
    func modInversePrime(_ prime: BigUInt) -> BigUInt {
        return self.modPow(prime - BigUInt(2), prime)
    }
}
