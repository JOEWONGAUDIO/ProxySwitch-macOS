import Darwin
import Foundation

enum TunUpstream {
    static func probe(_ profile: Profile) throws -> (socks: Bool, localPath: String?) {
        let address = try endpoint(profile)
        let path = try localPath(profile)
        let socks: Bool
        if profile.socksEnabled != false {
            socks = try Socket.withConnection(address) { try $0.socksGreeting(profile) }
            if !socks {
                guard profile.httpEnabled != false || profile.httpsEnabled != false else {
                    throw TunIssue.upstream
                }
                // A mixed profile may point to an HTTP-only port. Never send
                // proxy credentials on this fallback or contact a test site.
                try Socket.withConnection(address) { socket in
                    let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
                    let request = "OPTIONS * HTTP/1.1\r\nHost: \(host):\(profile.port)\r\nConnection: close\r\n\r\n"
                    let response = try socket.exchange(Array(request.utf8), count: 12)
                    let version = String(decoding: response.prefix(9), as: UTF8.self)
                    guard ["HTTP/1.0 ", "HTTP/1.1 "].contains(version),
                          (49...53).contains(response[9]), response.suffix(2).allSatisfy({ (48...57).contains($0) })
                    else { throw TunIssue.upstream }
                }
            }
        } else {
            socks = false
            try Socket.withConnection(address) { _ in () }
        }
        guard try localPath(profile) == path else { throw TunIssue.loop }
        return (socks, path)
    }

    private static func endpoint(_ profile: Profile) throws -> sockaddr_in {
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var address = sockaddr_in()
        guard !host.utf8.contains(0), inet_pton(AF_INET, host, &address.sin_addr) == 1,
              (1...223).contains(UInt32(bigEndian: address.sin_addr.s_addr) >> 24),
              (1...65535).contains(profile.port),
              profile.socksEnabled != false || profile.httpEnabled != false || profile.httpsEnabled != false
        else { throw TunIssue.profile }
        if profile.authenticationEnabled == true {
            let user = (profile.username ?? "").utf8
            let password = (profile.password ?? "").utf8
            guard (1...255).contains(user.count), password.count <= 255, !user.contains(0), !password.contains(0)
            else { throw TunIssue.profile }
        }
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(profile.port).bigEndian
        return address
    }

    // Passive check for monitoring. A local upstream needs a process bypass
    // so the tunnel never feeds the upstream's own connections back into it.
    static func localPath(_ profile: Profile) throws -> String? {
        let address = try endpoint(profile)
        guard try isLocal(address.sin_addr) else { return nil }
        let port = profile.port
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = Set(["\(host):\(port)", "*:\(port)", "[::]:\(port)", "[::ffff:\(host)]:\(port)"])
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpn"]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { throw TunIssue.loop }
        guard done.wait(timeout: .now() + 2) == .success else {
            if process.isRunning { process.terminate() }
            throw TunIssue.loop
        }
        guard process.terminationStatus == 0 else { throw TunIssue.loop }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        var candidate: pid_t?
        var owners = Set<pid_t>()
        for field in output.split(separator: "\n") {
            if field.first == "p" { candidate = pid_t(field.dropFirst()) }
            if field.first == "n", matches.contains(String(field.dropFirst())) {
                guard let candidate, candidate > 0 else { throw TunIssue.loop }
                owners.insert(candidate)
            }
        }
        guard owners.count == 1, let owner = owners.first else { throw TunIssue.loop }
        // PROC_PIDPATHINFO_MAXSIZE is a C macro unavailable in Swift.
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(owner, &path, UInt32(path.count)) > 0,
              let executable = String(validatingUTF8: path), executable.hasPrefix("/")
        else { throw TunIssue.loop }
        return executable
    }

    private static func isLocal(_ host: in_addr) throws -> Bool {
        if UInt32(bigEndian: host.s_addr) >> 24 == 127 { return true }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { throw TunIssue.loop }
        defer { freeifaddrs(first) }
        var next: UnsafeMutablePointer<ifaddrs>? = first
        while let current = next {
            next = current.pointee.ifa_next
            guard let addr = current.pointee.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if ip.s_addr == host.s_addr { return true }
        }
        return false
    }

    private struct Socket {
        let fd: Int32
        // One monotonic deadline per connection, including fragmented replies.
        let deadline = DispatchTime.now().uptimeNanoseconds + 3_000_000_000

        static func withConnection<T>(_ endpoint: sockaddr_in, _ action: (Socket) throws -> T) throws -> T {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw TunIssue.upstream }
            defer { Darwin.close(fd) }
            let socket = Socket(fd: fd)
            var on: Int32 = 1
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
            else { throw TunIssue.upstream }
            let rc = withUnsafePointer(to: endpoint) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(endpoint.sin_len))
                }
            }
            if rc < 0 {
                guard errno == EINPROGRESS else { throw TunIssue.upstream }
                try socket.wait(POLLOUT)
                var error: Int32 = 0
                var size = socklen_t(MemoryLayout.size(ofValue: error))
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else {
                    throw TunIssue.upstream
                }
            }
            return try action(socket)
        }

        private func wait(_ event: Int32) throws {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { throw TunIssue.upstream }
                let ms = Int32((deadline - now + 999_999) / 1_000_000)
                let n = poll(&item, 1, ms)
                if n < 0 && errno == EINTR { continue }
                guard n > 0, item.revents & item.events != 0 else { throw TunIssue.upstream }
                return
            }
        }

        func exchange(_ request: [UInt8], count: Int) throws -> [UInt8] {
            var response = [UInt8](repeating: 0, count: count)
            try request.withUnsafeBytes { buffer in
                var sent = 0
                while sent < buffer.count {
                    try wait(POLLOUT)
                    let n = Darwin.send(fd, buffer.baseAddress?.advanced(by: sent), buffer.count - sent, 0)
                    if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard n > 0 else { throw TunIssue.upstream }
                    sent += n
                }
            }
            try response.withUnsafeMutableBytes { buffer in
                var received = 0
                while received < buffer.count {
                    try wait(POLLIN)
                    let n = Darwin.recv(fd, buffer.baseAddress?.advanced(by: received), buffer.count - received, 0)
                    if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                    guard n > 0 else { throw TunIssue.upstream }
                    received += n
                }
            }
            return response
        }

        // A negotiation mismatch can fall back to HTTP. A failed authentication
        // never can. Stop after greeting/authentication, before any CONNECT.
        func socksGreeting(_ profile: Profile) throws -> Bool {
            let auth = profile.authenticationEnabled == true
            let hello: [UInt8] = auth ? [5, 2, 0, 2] : [5, 1, 0]
            guard let response = try? exchange(hello, count: 2), response[0] == 5 else { return false }
            if response[1] == 0 { return true }
            guard auth, response[1] == 2 else { return false }
            let username = (profile.username ?? "").utf8
            let password = (profile.password ?? "").utf8
            var packet: [UInt8] = [1, UInt8(username.count)]
            packet.reserveCapacity(3 + username.count + password.count)
            packet.append(contentsOf: username)
            packet.append(UInt8(password.count))
            packet.append(contentsOf: password)
            defer { _ = packet.withUnsafeMutableBytes { memset_s($0.baseAddress, $0.count, 0, $0.count) } }
            guard try exchange(packet, count: 2) == [1, 0] else { throw TunIssue.upstream }
            return true
        }
    }
}
