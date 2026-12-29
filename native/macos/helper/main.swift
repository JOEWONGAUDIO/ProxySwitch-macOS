// Compiled separately from the GUI. Only a verified private copy runs as root.
// No user defaults, app configuration files, shell command strings or plugins.
import Foundation
import Darwin

private let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
private let cleanEnvironment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C",
                                "HOME": "/var/root", "TMPDIR": directory.path]

private func child(_ path: String, _ args: [String]) -> Process {
    let process = Process()
    process.environment = cleanEnvironment
    process.currentDirectoryURL = directory
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return process
}

private func output(_ path: String, _ args: [String]) throws -> String {
    let process = child(path, args)
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw TunIssue.adapter }
    return String(decoding: data, as: UTF8.self)
}

private func snapshot(_ interface: String? = nil) throws -> TunTable {
    try TunTable(ipv4: output("/usr/sbin/netstat", ["-rnW", "-f", "inet"]),
                 ipv6: output("/usr/sbin/netstat", ["-rnW", "-f", "inet6"]), interface: interface)
}

// Only this child owns sing-box. EOF from the session manager also stops it if
// the manager exits unexpectedly. No process-name search or system-wide kill.
private func supervise(_ interface: String, _ v4: String, _ v6: String) throws {
    let control = try TunWire(STDIN_FILENO)
    guard try control.pending(5000), case .start(let request) = try control.receive()
    else { throw TunIssue.profile }
    let config = try request.configuration(interface: interface, ipv4: v4, ipv6: v6)
    let engine = child(directory.appendingPathComponent("sing-box").path, ["run", "-c", "stdin"])
    let input = Pipe()
    engine.standardInput = input
    try engine.run()
    defer {
        if engine.isRunning {
            engine.terminate()
            for _ in 0..<60 where engine.isRunning { usleep(50_000) }
            if engine.isRunning { kill(engine.processIdentifier, SIGKILL) }
        }
        engine.waitUntilExit()
    }
    try input.fileHandleForWriting.write(contentsOf: config)
    try input.fileHandleForWriting.close()
    while engine.isRunning {
        if try control.pending(150) { break }
    }
}

private final class Adapter {
    let interface: String
    let process: Process
    private var channel: TunWire?
    private var closed = false

    init(request: TunRequest, v4: String, v6: String) throws {
        guard let name = (10...250).map({ "utun\($0)" }).first(where: { (name: String) in if_nametoindex(name) == 0 })
        else { throw TunIssue.conflict }
        interface = name
        process = child(CommandLine.arguments[0], ["--engine", name, v4, v6])
        var sockets = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw TunIssue.adapter }
        let input = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
        channel = try TunWire(sockets[0])
        process.standardInput = input
        try process.run()
        try input.close()
        try channel?.send(.start(request))
        let ip6 = TunPrefix(String(v6.prefix { $0 != "/" }))?.address ?? ""
        for _ in 0..<100 {
            guard process.isRunning else { break }
            if if_nametoindex(name) != 0,
               let values = try? output("/sbin/ifconfig", [name]),
               values.contains("inet " + String(v4.prefix { $0 != "/" }) + " "),
               values.contains("inet6 " + ip6 + " ") {
                return
            }
            usleep(100_000)
        }
        stop()
        throw TunIssue.adapter
    }

    deinit { stop() }

    func stop() {
        guard !closed else { return }
        closed = true
        // Darwin withdraws all interface-bound routes when the last utun
        // descriptor closes. We never issue route delete, change or flush.
        channel = nil
        if process.processIdentifier > 0 { process.waitUntilExit() }
    }
}

private final class Session {
    private let peer: TunWire
    private var adapter: Adapter?
    private var installed = Set<TunPrefix>()
    private var existing = Set<TunPrefix>()
    private var request: TunRequest?

    init(_ peer: TunWire) { self.peer = peer }

    private func stop() throws {
        let previous = adapter?.interface
        adapter?.stop()
        adapter = nil
        request = nil
        if let previous {
            for _ in 0..<30 where if_nametoindex(previous) != 0 { usleep(50_000) }
            guard if_nametoindex(previous) == 0 else { throw TunIssue.conflict }
        }
    }

    private func start(_ request: TunRequest) throws {
        try request.validate()
        try peer.send(.starting)
        try stop()
        let before = try snapshot()
        let (v4, v6) = try before.adapterAddresses(proxy: request.host)
        let routes = try before.plan(proxy: request.host, address4: v4)
        let current = try Adapter(request: request, v4: v4, v6: v6)
        adapter = current
        for route in routes {
            // Never continue adding routes after the UI goes away.
            guard current.process.isRunning, try !peer.pending(0) else { throw TunIssue.interrupted }
            let args = try route.addArguments(interface: current.interface)
            // route(8) can print an error with exit status zero. A collision
            // aborts the whole setup, leaving the original row untouched.
            let result = try output("/sbin/route", args)
            guard result.hasPrefix("add "), !result.contains("File exists"), !result.contains("not in table")
            else { throw TunIssue.conflict }
        }
        let after = try snapshot(current.interface)
        installed = Set(routes)
        guard current.process.isRunning, installed.isSubset(of: after.installed),
              before.existing == after.existing else { throw TunIssue.conflict }
        existing = after.existing
        self.request = request
        try peer.send(.ready)
    }

    func run() throws {
        var last = ProcessInfo.processInfo.systemUptime
        defer { try? stop() }
        while true {
            if try peer.pending(200) {
                switch try peer.receive() {
                case .start(let request): try start(request)
                case .pause:
                    try stop()
                    try peer.send(.paused)
                default: throw TunIssue.profile
                }
                last = ProcessInfo.processInfo.systemUptime
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - last
            guard let adapter, let request else {
                guard elapsed < 45 else { throw TunIssue.interrupted }
                continue
            }
            guard adapter.process.isRunning else { throw TunIssue.interrupted }
            if elapsed >= 3 {
                let table = try snapshot(adapter.interface)
                if table.existing != existing { try start(request) }
                else if !installed.isSubset(of: table.installed) { throw TunIssue.interrupted }
                last = ProcessInfo.processInfo.systemUptime
            }
        }
    }
}

private func serve(_ token: String, _ uid: String, _ pid: String) throws {
    guard let id = UUID(uuidString: token), id.uuidString == token,
          let uid = uid_t(uid), let pid = pid_t(pid), pid > 1 else { throw TunIssue.profile }
    let peer = try TunWire()
    try peer.open(path: "/private/tmp/ProxySwitch-\(token)/control", listen: false)
    try peer.verify(uid: uid, pid: pid)
    do { try Session(peer).run() }
    catch { try? peer.send(.failed(error as? TunIssue ?? .adapter)) }
}

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
guard geteuid() == 0, args.count == 5 else { exit(1) }
do {
    switch args[1] {
    case "--session": try serve(args[2], args[3], args[4])
    case "--engine": try supervise(args[2], args[3], args[4])
    default: exit(1)
    }
} catch { exit(1) }
