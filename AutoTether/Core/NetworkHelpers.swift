import Foundation
import Darwin

struct LocalWiFiAddress: Equatable {
    let interfaceName: String
    let ipAddress: String
    let netmask: String
    let broadcastAddress: String?
    let guessedGateway: String?

    func contains(ip: String) -> Bool {
        guard let a = IPv4.toUInt32(ip),
              let selfIP = IPv4.toUInt32(ipAddress),
              let mask = IPv4.toUInt32(netmask) else { return false }
        return (a & mask) == (selfIP & mask)
    }
}

enum IPv4 {
    static func toUInt32(_ ip: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func fromUInt32(_ value: UInt32) -> String {
        var addr = in_addr(s_addr: value.bigEndian)
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }

    static func isBlockedDestination(_ ip: String) -> Bool {
        // Block loopback, link-local, multicast, unspecified
        if let v = toUInt32(ip) {
            let first = (v >> 24) & 0xFF
            let second = (v >> 16) & 0xFF
            if first == 0 || first == 127 { return true }
            if first == 169 && second == 254 { return true }
            if first >= 224 { return true }
            return false
        }
        let lower = ip.lowercased()
        if lower == "::1" || lower == "::" || lower.hasPrefix("fe80:") || lower.hasPrefix("ff") {
            return true
        }
        return false
    }
}

enum NetworkHelpers {
    /// Returns active IPv4 Wi-Fi / CarPlay local interface addresses (e.g. en0).
    static func wifiAddresses() -> [LocalWiFiAddress] {
        var result: [LocalWiFiAddress] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return result }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let name = String(cString: current.pointee.ifa_name)

            if isUp && !isLoopback,
               (name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap")),
               let sa = current.pointee.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET) {
                var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST)
                let ip = String(cString: hostBuf)

                if !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                    var maskStr = "255.255.255.0"
                    if let nm = current.pointee.ifa_netmask {
                        var maskBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(nm, socklen_t(nm.pointee.sa_len), &maskBuf, socklen_t(maskBuf.count), nil, 0, NI_NUMERICHOST)
                        maskStr = String(cString: maskBuf)
                    }
                    var bcast: String?
                    var gw: String?
                    if let ipNum = IPv4.toUInt32(ip), let maskNum = IPv4.toUInt32(maskStr) {
                        let net = ipNum & maskNum
                        bcast = IPv4.fromUInt32(net | ~maskNum)
                        gw = IPv4.fromUInt32(net | 1)
                    }
                    result.append(LocalWiFiAddress(
                        interfaceName: name,
                        ipAddress: ip,
                        netmask: maskStr,
                        broadcastAddress: bcast,
                        guessedGateway: gw
                    ))
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    /// Sends a single UDP announce datagram bound to `sourceIP` to `targetIP:port`.
    static func sendUDPAnnounce(payload: String, from sourceIP: String, to targetIP: String, port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var broadcast: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))

        var src = sockaddr_in()
        src.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        src.sin_family = sa_family_t(AF_INET)
        src.sin_port = 0
        inet_pton(AF_INET, sourceIP, &src.sin_addr)
        let bindRes = withUnsafePointer(to: &src) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else { return }

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        inet_pton(AF_INET, targetIP, &dst.sin_addr)

        let bytes = Array(payload.utf8)
        bytes.withUnsafeBytes { rawBuf in
            withUnsafePointer(to: &dst) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { dstPtr in
                    _ = sendto(fd, rawBuf.baseAddress, bytes.count, 0, dstPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
