import Foundation
import Darwin

#if !TUN_PACKAGED
// Direct swiftc builds and unit tests have no trusted runtime.
enum RuntimePins {
    static let engine = "", helper = ""
    static let minimumOS = 13
}
#endif

enum TunState: Equatable {
    case off(TunIssue?), starting, active(socks: Bool), stopping
}

enum TunAuthorization {
    // Arguments are quoted by AppleScript. Neither proxy details nor executable
    // content are interpolated into a privileged script. Only verified copies
    // in a root-owned, private directory can run with administrator privileges.
    static let appleScript = """
    on run argv
        set cmd to "exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root LC_ALL=C /bin/sh -c"
        repeat with arg in argv
            set cmd to cmd & " " & quoted form of (contents of arg)
        end repeat
        try
            with timeout of 31536000 seconds
                do shell script cmd with administrator privileges without altering line endings
            end timeout
            return "done"
        on error number n
            if n is -128 then return "cancelled"
            return "failed"
        end try
    end run
    """

    static let stage = #"""
    set -eu
    umask 077
    work=$(/usr/bin/mktemp -d /private/var/tmp/ProxySwitch.XXXXXXXX)
    trap '/bin/rm -f "$work/ProxySwitchTun" "$work/sing-box"; /bin/rmdir "$work"' EXIT
    cd "$work"
    install_checked() {
        [ -f "$1" ] && [ ! -L "$1" ] || exit 1
        (ulimit -f 262144; /bin/cat "$1") > "$2"
        result=$(/usr/bin/shasum -a 256 "$2")
        [ "${result%% *}" = "$3" ] || exit 1
        /bin/chmod 500 "$2"
    }
    install_checked "$1" ProxySwitchTun "$2"
    install_checked "$3" sing-box "$4"
    "$work/ProxySwitchTun" --session "$5" "$6" "$7"
    """#

    static func launch(token: String, output: Pipe) throws -> Process {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let helper = contents.appendingPathComponent("Helpers/ProxySwitchTun").path
        let engine = contents.appendingPathComponent("Resources/sing-box.bin").path
        guard RuntimePins.helper.count == 64, RuntimePins.engine.count == 64,
              FileManager.default.isExecutableFile(atPath: helper), FileManager.default.isReadableFile(atPath: engine)
        else { throw TunIssue.component }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript, stage, "ProxySwitch", helper, RuntimePins.helper,
                             engine, RuntimePins.engine, token, String(getuid()), String(getpid())]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
}

// One worker owns the authorized connection for its whole lifetime. Profile
// changes reuse the same session. Closing the socket tears the session down.
final class TunSession: @unchecked Sendable {
    private let lock = NSLock()
    private var desired: Profile?
    private var selection: Profile? { lock.withLock { desired } }

    init(_ profile: Profile) { desired = profile }

    @discardableResult
    func select(_ next: Profile?) -> Bool {
        lock.withLock {
            guard let current = desired, next?.matchesConnection(of: current) != true else { return false }
            desired = next
            return true
        }
    }

    private func preflight(_ profile: Profile) throws -> TunRequest {
        let upstream = try TunUpstream.probe(profile)
        let auth = profile.authenticationEnabled == true
        let request = TunRequest(host: profile.host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: profile.port, socks: upstream.socks, user: auth ? profile.username : nil,
            password: auth ? profile.password : nil, localPath: upstream.localPath)
        try request.validate()
        return request
    }

    private func authorize() throws -> (TunWire, Process) {
        let token = UUID().uuidString
        let directory = "/private/tmp/ProxySwitch-" + token
        guard mkdir(directory, 0o700) == 0 else { throw TunIssue.adapter }
        let path = directory + "/control"
        defer { unlink(path); rmdir(directory) }
        let listener = try TunWire()
        try listener.open(path: path, listen: true)
        let output = Pipe()
        let process = try TunAuthorization.launch(token: token, output: output)
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        while selection != nil, ProcessInfo.processInfo.systemUptime < deadline {
            if try listener.pending(150) {
                let peer = try TunWire(Darwin.accept(listener.fd, nil, nil))
                try peer.verify(uid: 0)
                return (peer, process)
            }
            if !process.isRunning {
                let response = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw response.hasPrefix("cancelled") ? TunIssue.cancelled : TunIssue.component
            }
        }
        if process.isRunning { process.terminate() }
        throw TunIssue.cancelled
    }

    func run(report: (TunState) -> Void) throws {
        guard let initial = selection else { return }
        var active = initial
        var request = try preflight(initial)
        guard selection != nil else { return }
        let (peer, process) = try authorize()
        defer {
            shutdown(peer.fd, SHUT_RDWR)
            for _ in 0..<100 where process.isRunning { usleep(50_000) }
        }
        // Recheck the local listener after the user has finished authorizing.
        guard try TunUpstream.localPath(active) == request.localPath else { throw TunIssue.loop }
        try peer.send(.start(request))
        var waiting = true
        var last = ProcessInfo.processInfo.systemUptime
        while let next = selection {
            if !waiting && !next.matchesConnection(of: active) {
                // Remove the old tunnel before connecting to another endpoint.
                try peer.send(.pause)
                waiting = true
                last = ProcessInfo.processInfo.systemUptime
            }
            if try peer.pending(125) {
                switch try peer.receive() {
                case .starting:
                    waiting = true
                    report(.starting)
                case .paused:
                    guard let profile = selection else { return }
                    active = profile
                    request = try preflight(active)
                    guard selection != nil else { return }
                    try peer.send(.start(request))
                case .ready:
                    waiting = false
                    if selection?.matchesConnection(of: active) == true { report(.active(socks: request.socks)) }
                case .failed(let reason): throw reason
                default: throw TunIssue.interrupted
                }
                last = ProcessInfo.processInfo.systemUptime
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - last
            if waiting && elapsed > 45 { throw TunIssue.adapter }
            if !waiting && elapsed >= 4 {
                guard try TunUpstream.localPath(active) == request.localPath else { throw TunIssue.loop }
                last = ProcessInfo.processInfo.systemUptime
            }
        }
    }
}
