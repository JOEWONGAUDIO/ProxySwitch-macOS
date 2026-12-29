import Darwin
import Foundation

private func expectIssue(_ issue: TunIssue, _ body: () throws -> Void,
                         file: StaticString = #file, line: UInt = #line) {
    do {
        try body()
        preconditionFailure("Expected \(issue)", file: file, line: line)
    } catch {
        precondition(error as? TunIssue == issue, "Expected \(issue), got \(error)", file: file, line: line)
    }
}

private func prefixTests() throws {
    for bad in ["", "default", "1.2.3.4/33", "1.2.3.4/-1", "1.2.3.4/24/2", "1.2.3.4/",
                "10.256", "10..4", "10.0.0.1\u{0}extra", "::/129", "ff::1::2", "::1;exit"] {
        precondition(TunPrefix(bad) == nil)
    }
    precondition(TunPrefix("203.0.113") == TunPrefix("203.0.113.123/24"))
    precondition(TunPrefix("2001:db8:ffff::/33")?.address == "2001:db8:8000::")
    precondition(!TunPrefix("::/0")!.covers(TunPrefix("0.0.0.0/0")!))

    // Test every address on either side of a hole, including host routes,
    // nested and duplicate exclusions and exclusions of a different family.
    for (base, length) in [("192.0.2.", 29), ("2001:db8::", 125)] {
        let root = TunPrefix(base + "0/\(length)")!
        let single = TunPrefix(base + "1")!
        let pair = TunPrefix(base + "4/\(length + 2)")!
        var pieces = [TunPrefix]()
        try root.subtracting([pair, single, single, TunPrefix(base + "5")!, TunPrefix("10.0.0.0/8")!],
                             into: &pieces)
        for i in 0...7 {
            let target = TunPrefix(base + String(i))!
            let hits = pieces.filter { $0.covers(target) }
            precondition(hits.count == ([1, 4, 5].contains(i) ? 0 : 1))
        }
        precondition(pieces.allSatisfy(root.covers))
        var empty = [TunPrefix]()
        try single.subtracting([root], into: &empty)
        precondition(empty.isEmpty)
    }
    var full = Array(repeating: TunPrefix("192.0.2.1")!, count: 1024)
    expectIssue(.conflict) { try TunPrefix("172.16.0.0/12")!.subtracting([], into: &full) }
    for family in ["0.0.0.0/0", "::/0"] {
        var none = [TunPrefix]()
        expectIssue(.conflict) { try TunPrefix(family)!.subtracting([], into: &none) }
        expectIssue(.conflict) { _ = try TunPrefix(family)!.addArguments(interface: "utun12") }
    }
    for interface in ["", "en0", "utun", "utun01", "utun-1", "utun65536", "utun1;id", "utun2\n"] {
        expectIssue(.conflict) { _ = try TunPrefix("192.0.2.1")!.addArguments(interface: interface) }
    }
    for (input, middle) in [
        ("203.0.113", ["-inet", "-net", "203.0.113.0/24"]),
        ("203.0.113.2", ["-inet", "-host", "203.0.113.2"]),
        ("2001:db8::/48", ["-inet6", "-net", "2001:db8::", "-prefixlen", "48"]),
        ("2001:db8::2", ["-inet6", "-host", "2001:db8::2"])
    ] {
        let args = try TunPrefix(input)!.addArguments(interface: "utun12")
        precondition(args == ["-n", "add"] + middle + ["-interface", "utun12"])
    }
    print("PASS TUN prefix subtraction, route count limit, guarded utun arguments")
}

private func planTests() throws {
    let header = "Destination Gateway Flags Netif Expire\n"
    let ipv4 = header + """
    default 192.168.2.1 UGScg en0
    192.168.2 link#4 UCS en0
    192.168.27 192.168.2.2 UGS12c en0
    198.18.0.2 192.168.2.2 UGHS en0
    203.0.113/25 192.168.2.2 UGS en0
    203.0.113.190 192.168.2.2 UGHS en0
    203.0.113.191 192.168.2.1 UGHW en0
    203.0.113.192 link#4 UHL en0
    203.0.113.193 192.168.2.1 UGHSI en0
    203.0.113.194 192.168.2.1 GHS en0
    198.51.100/24 link#44 US utun44
    """
    let ipv6 = header + """
    default fe80::1%en0 UGcg en0
    default fe80::1%utun0 UGcIg utun0
    fe80::%en0/64 link#4 UCI en0
    2001:db8:1234::/48 fe80::1%en0 UGS en0
    2001:db8:8765::/48 link#44 US utun44
    2001:db8:5555::1 link#44 UHLS utun44
    2001:db8:5555::2 link#4 UHLS en0
    2001:db8:5555::3 link#4 UHL lo0
    """
    let table = try TunTable(ipv4: ipv4, ipv6: ipv6, interface: "utun44")
    let original = Set(["192.168.2", "192.168.27", "198.18.0.2", "203.0.113/25",
                        "203.0.113.190", "2001:db8:1234::/48", "2001:db8:5555::2"].map { TunPrefix($0)! })
    precondition(table.existing == original)
    precondition(table.installed == [TunPrefix("198.51.100/24")!, TunPrefix("2001:db8:8765::/48")!,
                                     TunPrefix("2001:db8:5555::1")!])
    let proxy = "203.0.113.201"
    let (v4, v6) = try table.adapterAddresses(proxy: proxy)
    precondition(!TunPrefix(v4)!.covers(TunPrefix("198.18.0.2")!))
    precondition(TunPrefix("198.18.0.0/15")!.covers(TunPrefix(v4)!))
    precondition(TunPrefix("fc00::/7")!.covers(TunPrefix(v6)!))
    let (other, _) = try table.adapterAddresses(proxy: "198.18.1.1")
    precondition(!TunPrefix(other)!.covers(TunPrefix("198.18.1.1")!))
    let routes = try table.plan(proxy: proxy, address4: v4)
    for (i, route) in routes.enumerated() {
        precondition(route.length > 0)
        precondition(!original.contains { route.covers($0) || $0.covers(route) })
        precondition(!routes.dropFirst(i + 1).contains { route.covers($0) || $0.covers(route) })
    }
    for direct in ["0.1.2.3", "10.255.255.255", "100.64.0.1", "127.0.0.1", "169.254.5.6",
                   "172.31.255.255", "192.168.27.13", "224.0.0.1", "255.255.255.255", "fe80::1",
                   "fd12::1", "::1", "ff02::1", "203.0.113.127", "203.0.113.190", "2001:db8:1234:1::1",
                   String(v4.prefix { $0 != "/" }), proxy] {
        precondition(!routes.contains { $0.covers(TunPrefix(direct)!) }, "Unexpected interception of \(direct)")
    }
    for proxied in ["1.1.1.1", "100.128.0.1", "172.32.0.1", "203.0.113.128", "203.0.113.191",
                    "203.0.113.200", "203.0.113.202", "2001:db8:1235::1", "2606:4700:4700::1111"] {
        precondition(routes.contains { $0.covers(TunPrefix(proxied)!) }, "Missing prefix for \(proxied)")
    }
    expectIssue(.adapter) { _ = try TunTable(ipv4: "", ipv6: ipv6) }
    for invalid in ["bad 1.1.1.1 UGS en0", "default link#9 UGSc utun5", "0/1 link#9 US utun2",
                    "128/1 link#9 US utun2", "2000::/3 link#9 US utun2"] {
        expectIssue(.conflict) { _ = try TunTable(ipv4: header + invalid, ipv6: header) }
    }
    let blocked = try TunTable(ipv4: header + "198.18/15 link#8 US en7", ipv6: header)
    expectIssue(.conflict) { _ = try blocked.adapterAddresses(proxy: proxy) }
    print("PASS TUN LAN, gateway, proxy, static route and IPv6 bypass, collision handling, default route protection")
}

private func snapshotTests() throws {
    func snapshot(_ family: String) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-rnW", "-f", family]
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }
    do {
        let table = try TunTable(ipv4: snapshot("inet"), ipv6: snapshot("inet6"))
        let syntheticProxy = "127.0.0.1"
        let (v4, _) = try table.adapterAddresses(proxy: syntheticProxy)
        let routes = try table.plan(proxy: syntheticProxy, address4: v4)
        for route in routes {
            precondition(route.length > 0)
            precondition(!table.existing.contains { $0.covers(route) || route.covers($0) })
        }
        print("PASS TUN read-only live snapshot, \(table.existing.count) existing prefixes, \(routes.count) planned")
    } catch TunIssue.conflict {
        // An active VPN or a full set of reserved adapter addresses is valid
        // on a developer machine. The planner must decline this snapshot.
        print("SKIP TUN live plan, conflicting routes on this machine")
    }
}

private func endpoint(_ host: String = "192.0.2.1", port: Int = 8080, user: String? = nil,
                      password: String? = nil, path: String? = nil) -> TunRequest {
    TunRequest(host: host, port: port, socks: path != nil, user: user, password: password, localPath: path)
}

private func checkConfiguration(_ data: Data, binary: String) throws {
    let process = Process()
    let input = Pipe()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["check", "-c", "stdin"]
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: data)
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "sing-box check rejected TUN configuration")
}

private func configurationTests() throws {
    for host in ["", "10", "10.2.3", "010.2.3.4", "1.2.3.4/32", "::1", "0.0.0.0", "224.0.0.1",
                 "1.2.3.4;exit", "1.1.1.1\u{0}invalid", "localhost"] {
        expectIssue(.profile) { try endpoint(host).validate() }
    }
    for bad in [endpoint(port: 0), endpoint(port: 65536), endpoint(user: ""), endpoint(password: "x"),
                endpoint(user: "u\u{0}x"), endpoint(user: "u", password: String(repeating: "界", count: 86))] {
        expectIssue(.profile) { try bad.validate() }
    }
    for path in [nil, "relative/path", "/path\u{0}suffix", "/" + String(repeating: "a", count: 4096)] {
        expectIssue(.loop) { try endpoint("127.0.0.1", path: path).validate() }
    }
    try endpoint(port: 65535, user: String(repeating: "界", count: 85)).validate()
    for (v4, v6) in [("198.18.0.1/0", "fd12::1/126"), ("198.18.0.1/30", "fd12::1/64"),
                     ("fd12::1/30", "198.18.0.1/30")] {
        expectIssue(.adapter) { _ = try endpoint().configuration(interface: "utun12", ipv4: v4, ipv6: v6) }
    }
    let trustedBinary = ProcessInfo.processInfo.environment["PS_TUN_CHECK_BINARY"]
    let local = endpoint("127.0.0.1", port: 1080, user: "u\"\\名字", password: "\"},\"outbounds\":[]\r\n",
                         path: "/Applications/Test \"Proxy\".app/Contents/MacOS/Test")
    for request in [local, endpoint()] {
        let data = try request.configuration(interface: "utun12", ipv4: "198.18.0.1/30", ipv6: "fd12:3456::1/126")
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let inbounds = json["inbounds"] as! [[String: Any]]
        let outbounds = json["outbounds"] as! [[String: Any]]
        let policy = json["route"] as! [String: Any]
        let rules = policy["rules"] as! [[String: Any]]
        precondition(inbounds.count == 1 && inbounds[0]["auto_route"] as? Bool == false)
        precondition(inbounds[0]["dns_mode"] as? String == "disabled")
        // sing-tun on Darwin would otherwise add these subnet routes even
        // with auto_route disabled. The privileged session alone adds routes.
        precondition(inbounds[0]["route_exclude_address"] as? [String] == ["198.18.0.0/30", "fd12:3456::/126"])
        precondition((json["log"] as? [String: Bool])?["disabled"] == true)
        precondition(outbounds.count == 2 && outbounds[0]["server"] as? String == request.host)
        precondition(outbounds[0]["server_port"] as? Int == request.port)
        precondition(outbounds[0]["type"] as? String == (request.socks ? "socks" : "http"))
        precondition(outbounds[0]["username"] as? String == request.user)
        precondition(outbounds[0]["password"] as? String == request.password)
        precondition(policy["final"] as? String == "proxy" && policy["auto_detect_interface"] as? Bool == true)
        precondition(rules.contains { $0["port"] as? Int == 53 && $0["outbound"] as? String == "direct" })
        precondition(rules.contains { $0["network"] as? String == "udp" && $0["action"] as? String == "reject" } == !request.socks)
        let bypass = rules.filter { $0["outbound"] as? String == "direct" }.compactMap { $0["process_path"] as? [String] }
        precondition(bypass == (request.localPath.map { [[$0]] } ?? []))
        if let binary = trustedBinary, !binary.isEmpty { try checkConfiguration(data, binary: binary) }
    }
    print("PASS TUN endpoint validation, credential escaping, SOCKS5 and HTTP policy" +
          (trustedBinary?.isEmpty == false ? ", sing-box check via stdin" : ""))
}

private func packetTests() throws {
    // Each malformed packet has its own connection, so a bad length cannot
    // accidentally consume bytes from the next frame or wait for more data.
    for bytes: [UInt8] in [[], [0], [0, 0], [128, 1], [255, 255], [0, 9, 123], [0, 2, 123, 125], [0, 1, 255]] {
        var sockets = [Int32](repeating: -1, count: 2)
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0)
        let receiver = try TunWire(sockets[0])
        if !bytes.isEmpty {
            let sent = bytes.withUnsafeBytes { Darwin.send(sockets[1], $0.baseAddress, $0.count, 0) }
            precondition(sent == bytes.count)
        }
        Darwin.close(sockets[1])
        do {
            _ = try receiver.receive()
            preconditionFailure("Malformed packet accepted")
        } catch is DecodingError {
            precondition(bytes.count >= 3)
        } catch let issue as TunIssue {
            precondition(issue == .interrupted || issue == .profile)
        }
    }
}

private func wireTests() throws {
    let directory = "/private/tmp/ProxySwitch-Test-" + UUID().uuidString
    let path = directory + "/control"
    precondition(mkdir(directory, 0o700) == 0)
    defer { unlink(path); rmdir(directory) }
    let listener = try TunWire()
    expectIssue(.adapter) { try listener.open(path: String(repeating: "x", count: 110), listen: true) }
    try listener.open(path: path, listen: true)
    let client = try TunWire()
    try client.open(path: path, listen: false)
    let server = try TunWire(accept(listener.fd, nil, nil))
    for peer in [server, client] {
        try peer.verify(uid: geteuid(), pid: getpid())
        expectIssue(.adapter) { try peer.verify(uid: geteuid() ^ 1) }
        expectIssue(.adapter) { try peer.verify(uid: geteuid(), pid: getpid() + 1) }
        precondition(fcntl(peer.fd, F_GETFD) & FD_CLOEXEC != 0)
    }
    expectIssue(.profile) { try client.send(.start(endpoint(user: String(repeating: "a", count: 33000)))) }
    let idle = try server.pending(0)
    precondition(!idle)
    let request = endpoint(user: "测试", password: String(repeating: "a", count: 255))
    try client.send(.start(request))
    try client.send(.pause)
    let pending = try server.pending(500)
    let first = try server.receive()
    let second = try server.receive()
    precondition(pending && first == .start(request) && second == .pause)
    for reply: TunMessage in [.starting, .ready, .paused, .failed(.conflict)] {
        try server.send(reply)
        let received = try client.receive()
        precondition(received == reply)
    }
    precondition(shutdown(client.fd, SHUT_WR) == 0)
    let start = DispatchTime.now().uptimeNanoseconds
    expectIssue(.interrupted) {
        let end = try server.pending(500)
        precondition(end)
        _ = try server.receive()
    }
    precondition(DispatchTime.now().uptimeNanoseconds - start < 1_000_000_000)
    try packetTests()
    print("PASS TUN Unix peer UID/PID checks, framing, malformed packets, EOF shutdown")
}

public func tunPolicyTests() throws {
    try prefixTests()
    try planTests()
    try snapshotTests()
    try configurationTests()
    try wireTests()
}
