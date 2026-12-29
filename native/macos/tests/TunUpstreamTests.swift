import Darwin
import Foundation

// Listen only on the loopback interface. The fixture checks every byte the
// client sends and never opens an outbound connection or changes any settings.
private func loopback(_ run: (Profile, Int32) throws -> Void) throws {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    precondition(fd >= 0)
    defer { Darwin.close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
    var size = socklen_t(address.sin_len)
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            precondition(bind(fd, $0, size) == 0)
            precondition(getsockname(fd, $0, &size) == 0)
        }
    }
    let profile = Profile(host: "127.0.0.1", port: Int(UInt16(bigEndian: address.sin_port)))
    do {
        _ = try TunUpstream.localPath(profile)
        preconditionFailure("A bound but non-listening socket must not create a bypass")
    } catch TunIssue.loop {}
    precondition(listen(fd, 3) == 0)
    try run(profile, fd)
}

private func serve(_ listener: Int32, _ conversations: [[([UInt8], [UInt8])]]) -> DispatchSemaphore {
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        for conversation in conversations {
            var incoming = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            precondition(poll(&incoming, 1, 5000) > 0)
            let socket = accept(listener, nil, nil)
            precondition(socket >= 0)
            defer { Darwin.close(socket) }
            var timeout = timeval(tv_sec: 4, tv_usec: 0)
            let size = socklen_t(MemoryLayout.size(ofValue: timeout))
            precondition(setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0)
            for (request, response) in conversation {
                var bytes = [UInt8](repeating: 0, count: request.count)
                let count = recv(socket, &bytes, bytes.count, MSG_WAITALL)
                precondition(count == request.count && bytes == request)
                for var byte in response { precondition(send(socket, &byte, 1, 0) == 1) }
            }
            var extra: UInt8 = 0
            precondition(recv(socket, &extra, 1, 0) == 0, "Unexpected traffic after preflight")
        }
        done.signal()
    }
    return done
}

func tunUpstreamTests() throws {
    for host in ["0.0.0.0", "127.0.0.1\u{0}extra", "255.255.255.255", "localhost"] {
        do {
            _ = try TunUpstream.probe(Profile(host: host))
            preconditionFailure("Invalid host")
        } catch TunIssue.profile {}
    }
    try loopback { profile, fd in
        let done = serve(fd, [[([5, 1, 0], [5, 0])]])
        let result = try TunUpstream.probe(profile)
        let expected = try TunUpstream.localPath(profile)
        precondition(result.socks && expected != nil && result.localPath == expected)
        precondition(done.wait(timeout: .now() + 5) == .success)

        var http = profile
        http.socksEnabled = false
        let tcp = serve(fd, [[]])
        let httpResult = try TunUpstream.probe(http)
        precondition(!httpResult.socks && httpResult.localPath == expected)
        precondition(tcp.wait(timeout: .now() + 5) == .success)

        let options = "OPTIONS * HTTP/1.1\r\nHost: \(profile.address)\r\nConnection: close\r\n\r\n"
        let mixed = serve(fd, [[([5, 1, 0], [5, 255])],
                               [(Array(options.utf8), Array("HTTP/1.1 407".utf8))]])
        let fallback = try TunUpstream.probe(profile)
        precondition(!fallback.socks && fallback.localPath == expected)
        precondition(mixed.wait(timeout: .now() + 5) == .success)

        var auth = profile
        auth.authenticationEnabled = true
        auth.username = "u"
        auth.password = "p"
        for status: UInt8 in [0, 1] {
            let authDone = serve(fd, [[([5, 2, 0, 2], [5, 2]), ([1, 1, 117, 1, 112], [1, status])]])
            do {
                let authenticated = try TunUpstream.probe(auth)
                precondition(authenticated.socks && status == 0)
            } catch TunIssue.upstream { precondition(status == 1) }
            precondition(authDone.wait(timeout: .now() + 5) == .success)
        }
        var pending = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        precondition(poll(&pending, 1, 0) == 0, "Must not retry HTTP after failed SOCKS authentication")
    }
    print("PASS TUN loopback listener, SOCKS5 auth, HTTP-only and mixed protocol fallback")
}
