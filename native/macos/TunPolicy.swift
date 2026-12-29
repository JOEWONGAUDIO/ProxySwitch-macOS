import Foundation
import Darwin

enum TunIssue: String, Error, Codable {
    case profile, upstream, loop, component, adapter, cancelled, conflict, interrupted, select
}

// The privileged side accepts a typed proxy endpoint only. The caller cannot
// choose a binary, script, route, interface name, or arbitrary sing-box config.
struct TunRequest: Codable, Equatable {
    let host: String
    let port: Int
    let socks: Bool
    let user: String?
    let password: String?
    let localPath: String?

    func validate() throws {
        guard let ip = TunPrefix(host), ip.bytes.count == 4, ip.length == 32,
              ip.address == host, (1...223).contains(ip.bytes[0]),
              (1...65535).contains(port), user?.isEmpty != true,
              user != nil || password == nil,
              [user, password].compactMap({ $0 }).allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 255 })
        else { throw TunIssue.profile }
        if let localPath {
            guard localPath.hasPrefix("/"), !localPath.utf8.contains(0), localPath.utf8.count <= 4096
            else { throw TunIssue.loop }
        } else if ip.bytes.first == 127 { throw TunIssue.loop }
    }

    func configuration(interface: String, ipv4: String, ipv6: String) throws -> Data {
        try validate()
        var outbound: [String: Any] = ["type": socks ? "socks" : "http", "tag": "proxy",
                                        "server": host, "server_port": port]
        if socks { outbound["version"] = "5" }
        if let user {
            outbound["username"] = user
            outbound["password"] = password ?? ""
        }
        var rules = [[String: Any]]()
        if let localPath {
            rules.append(["process_path": [localPath], "action": "route", "outbound": "direct"])
        }
        rules.append(["port": 53, "action": "route", "outbound": "direct"])
        if !socks { rules.append(["network": "udp", "action": "reject"]) }
        rules.append(["network": "icmp", "action": "reject"])
        // The Darwin auto-route implementation may replace a conflicting route.
        // Instead, the helper adds only non-overlapping prefixes to its new utun.
        // Even with auto_route off, sing-tun on Darwin otherwise adds the
        // two adapter subnets itself. Exclude the masked subnets as well.
        guard let first = TunPrefix(ipv4), first.width == 32, first.length == 30,
              let second = TunPrefix(ipv6), second.width == 128, second.length == 126
        else { throw TunIssue.adapter }
        let inbound: [String: Any] = [
            "route_exclude_address": [first.address + "/30", second.address + "/126"],
            "type": "tun", "interface_name": interface, "address": [ipv4, ipv6], "mtu": 1500,
            "stack": "gvisor", "auto_route": false, "dns_mode": "disabled"
        ]
        let routing: [String: Any] = ["auto_detect_interface": true, "rules": rules, "final": "proxy"]
        return try JSONSerialization.data(withJSONObject: [
            "log": ["disabled": true], "inbounds": [inbound],
            "outbounds": [outbound, ["type": "direct", "tag": "direct"]], "route": routing
        ] as [String: Any])
    }
}

// Numeric IP prefixes in network byte order. Darwin's netstat abbreviates
// whole-octet IPv4 prefixes and omits /32 and /128 on host routes.
struct TunPrefix: Hashable {
    let bytes: [UInt8]
    let length: Int
    var width: Int { bytes.count * 8 }

    private init(_ bytes: [UInt8], _ length: Int) {
        self.bytes = bytes
        self.length = length
    }

    init?(_ input: String) {
        let parts = input.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !input.utf8.contains(0) else { return nil }
        var raw = String(parts[0])
        let v6 = raw.contains(":")
        var bits = 128
        if !v6 {
            let count = raw.split(separator: ".", omittingEmptySubsequences: false).count
            guard (1...4).contains(count) else { return nil }
            raw += String(repeating: ".0", count: 4 - count)
            bits = count * 8
        }
        var bytes = [UInt8](repeating: 0, count: v6 ? 16 : 4)
        if parts.count == 2 {
            guard let value = Int(parts[1]), (0...bytes.count * 8).contains(value) else { return nil }
            bits = value
        }
        guard inet_pton(v6 ? AF_INET6 : AF_INET, raw, &bytes) == 1 else { return nil }
        for i in bytes.indices {
            bytes[i] &= UInt8.max << min(8, max(0, 8 * (i + 1) - bits))
        }
        self.init(bytes, bits)
    }

    var address: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = inet_ntop(width == 32 ? AF_INET : AF_INET6, bytes, &buffer, socklen_t(buffer.count))
        return String(cString: buffer)
    }

    func covers(_ other: TunPrefix) -> Bool {
        guard width == other.width, length <= other.length else { return false }
        let n = length / 8, bits = length % 8
        return bytes.prefix(n) == other.bytes.prefix(n) &&
            (bits == 0 || bytes[n] == other.bytes[n] & (UInt8.max << (8 - bits)))
    }

    // Split only along boundaries of excluded networks, never producing a /0.
    func subtracting(_ excluded: [TunPrefix], into result: inout [TunPrefix]) throws {
        if excluded.contains(where: { $0.covers(self) }) { return }
        let inside = excluded.filter(covers)
        if inside.isEmpty {
            guard length > 0, result.count < 1024 else { throw TunIssue.conflict }
            result.append(self)
            return
        }
        var high = bytes
        high[length / 8] |= 128 >> (length % 8)
        try TunPrefix(bytes, length + 1).subtracting(inside, into: &result)
        try TunPrefix(high, length + 1).subtracting(inside, into: &result)
    }

    func addArguments(interface: String) throws -> [String] {
        guard length > 0, interface.hasPrefix("utun"), let index = UInt16(interface.dropFirst(4)),
              interface == "utun\(index)" else { throw TunIssue.conflict }
        var args = ["-n", "add", width == 32 ? "-inet" : "-inet6", length == width ? "-host" : "-net"]
        if width == 32 && length < width { args.append("\(address)/\(length)") }
        else {
            args.append(address)
            if length < width { args += ["-prefixlen", String(length)] }
        }
        return args + ["-interface", interface]
    }
}

struct TunTable {
    private(set) var existing = Set<TunPrefix>()
    private(set) var installed = Set<TunPrefix>()
    private static let global6 = TunPrefix("2000::/3")!

    init(ipv4: String, ipv6: String, interface: String? = nil) throws {
        for table in [ipv4, ipv6] {
            guard table.contains("Destination"), table.contains("Netif") else { throw TunIssue.adapter }
            for line in table.split(whereSeparator: \.isNewline) {
                let row = line.split(whereSeparator: \.isWhitespace)
                guard row.count >= 4, row[0] != "Destination" else { continue }
                let flags = row[2], name = String(row[3])
                guard flags.contains("U"), !flags.contains("I") else { continue }
                if row[0] == "default" {
                    if name.hasPrefix("utun") { throw TunIssue.conflict }
                    continue
                }
                // Cache and cloned rows come and go with traffic. A static
                // IPv6 host route on a point-to-point link can also have L.
                guard !flags.contains("W"), (!flags.contains("L") || flags.contains("S")),
                      !row[0].contains("%") else { continue }
                guard let prefix = TunPrefix(String(row[0])) else { throw TunIssue.conflict }
                if interface == name {
                    installed.insert(prefix)
                    continue
                }
                if prefix.width == 32 {
                    guard prefix.length > 1 else { throw TunIssue.conflict }
                } else if prefix.covers(Self.global6) { throw TunIssue.conflict }
                existing.insert(prefix)
            }
        }
    }

    func plan(proxy: String, address4: String) throws -> [TunPrefix] {
        let exceptions = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
                          "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/3", proxy, address4]
        let excluded = try exceptions.map { value -> TunPrefix in
            guard let network = TunPrefix(value) else { throw TunIssue.profile }
            return network
        } + existing
        var routes = [TunPrefix]()
        for root in [TunPrefix("0.0.0.0/1")!, TunPrefix("128.0.0.0/1")!, Self.global6] {
            try root.subtracting(excluded, into: &routes)
        }
        guard routes.contains(where: { $0.width == 32 }) else { throw TunIssue.conflict }
        return routes
    }

    func adapterAddresses(proxy: String) throws -> (String, String) {
        guard let server = TunPrefix(proxy) else { throw TunIssue.profile }
        // Choose a free benchmarking /30 and a locally generated ULA /126.
        for i in 0..<512 {
            let v4 = "198.\(18 + i / 256).\(i % 256).1/30"
            let prefix = TunPrefix(v4)!
            if prefix.covers(server) || existing.contains(where: { prefix.covers($0) || $0.covers(prefix) }) { continue }
            let v6 = String(format: "fd%02x:%04x:%04x::1/126", UInt8.random(in: .min ... .max),
                            UInt16.random(in: .min ... .max), UInt16.random(in: .min ... .max))
            let prefix6 = TunPrefix(v6)!
            if !existing.contains(where: { prefix6.covers($0) || $0.covers(prefix6) }) { return (v4, v6) }
        }
        throw TunIssue.conflict
    }
}

enum TunMessage: Codable, Equatable {
    case start(TunRequest), pause, paused, starting, ready, failed(TunIssue)
}

// A private, one-session Unix socket. Never send credentials via shell text,
// process arguments, environment variables, or a temporary sing-box config.
final class TunWire {
    let fd: Int32
    private static let maxFrame = 32 * 1024

    init(_ descriptor: Int32 = socket(AF_UNIX, SOCK_STREAM, 0)) throws {
        fd = descriptor
        guard fd >= 0 else { throw TunIssue.adapter }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
        else { throw TunIssue.adapter }
    }

    deinit { if fd >= 0 { Darwin.close(fd) } }

    func open(path: String, listen: Bool) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let pathBytes = Array(path.utf8) + [UInt8(0)]
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw TunIssue.adapter }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
        let size = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listen ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        guard result == 0, !listen || Darwin.listen(fd, 1) == 0 else { throw TunIssue.adapter }
    }

    func verify(uid: uid_t, pid: pid_t? = nil) throws {
        var user = uid_t.max, group = gid_t.max
        guard getpeereid(fd, &user, &group) == 0, user == uid else { throw TunIssue.adapter }
        if let pid {
            var process: pid_t = 0
            var length = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0, process == pid
            else { throw TunIssue.adapter }
        }
    }

    func pending(_ milliseconds: Int32) throws -> Bool {
        var state = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let result = Darwin.poll(&state, 1, milliseconds)
        if result == 0 || (result < 0 && errno == EINTR) { return false }
        guard result == 1, state.revents & Int16(POLLIN) != 0 else { throw TunIssue.interrupted }
        return true
    }

    private func transfer(_ buffer: inout Data, sending: Bool) throws {
        try buffer.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                let start = bytes.baseAddress!.advanced(by: offset)
                let count = sending ? Darwin.send(fd, start, bytes.count - offset, 0)
                                    : Darwin.recv(fd, start, bytes.count - offset, 0)
                if count == -1 && errno == EINTR { continue }
                guard count > 0 else { throw TunIssue.interrupted }
                offset += count
            }
        }
    }

    func send(_ message: TunMessage) throws {
        let data = try JSONEncoder().encode(message)
        guard data.count <= Self.maxFrame else { throw TunIssue.profile }
        var frame = Data([UInt8(data.count >> 8), UInt8(data.count & 255)])
        frame.append(data)
        try transfer(&frame, sending: true)
    }

    func receive() throws -> TunMessage {
        var header = Data(count: 2)
        try transfer(&header, sending: false)
        let size = Int(header[0]) * 256 + Int(header[1])
        guard (1...Self.maxFrame).contains(size) else { throw TunIssue.profile }
        var data = Data(count: size)
        try transfer(&data, sending: false)
        return try JSONDecoder().decode(TunMessage.self, from: data)
    }
}
