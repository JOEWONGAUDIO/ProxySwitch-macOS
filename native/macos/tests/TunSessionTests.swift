import Darwin
import Foundation

func tunSessionTests() throws {
    var profile = Profile(host: "192.0.2.10", port: 1080)
    let session = TunSession(profile)
    profile.name = "Renamed"
    precondition(!session.select(profile))
    profile.port += 1
    precondition(session.select(profile))
    profile.authenticationEnabled = true
    profile.username = "sample"
    precondition(session.select(profile))
    precondition(session.select(nil))
    precondition(!session.select(profile), "A stopped session must not restart")
    try session.run { _ in preconditionFailure("Stopped session initiated authorization") }

    // Compile the real AppleScript without executing it. Exercise only the
    // shell copy/verification step, unprivileged, with harmless fixtures.
    let files = FileManager.default
    let tmp = files.temporaryDirectory.appendingPathComponent("Proxy Switch's \(UUID().uuidString)")
    try files.createDirectory(at: tmp, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: tmp) }
    _ = try SystemCommand.run("/usr/bin/osacompile", ["-o", tmp.appendingPathComponent("test.scpt").path,
                                                      "-e", TunAuthorization.appleScript])
    guard geteuid() != 0 else { print("SKIP unprivileged TUN staging under root"); return }
    let helper = tmp.appendingPathComponent("mock helper")
    let engine = tmp.appendingPathComponent("mock engine")
    let marker = tmp.appendingPathComponent("result")
    let fixture = """
    #!/bin/sh
    set -eu
    test "$1" = --session
    test -x ./sing-box
    /bin/pwd > "$2"
    """
    try Data(fixture.utf8).write(to: helper)
    try Data("mock".utf8).write(to: engine)
    func hash(_ path: URL) throws -> String {
        let result = try SystemCommand.run("/usr/bin/shasum", ["-a", "256", path.path])
        return String(result.prefix(64))
    }
    let h = try hash(helper), e = try hash(engine)
    func stage(_ a: String, _ b: String) throws {
        _ = try SystemCommand.run("/bin/sh", ["-c", TunAuthorization.stage, "ProxySwitch",
            helper.path, a, engine.path, b, marker.path, "0", "0"])
    }
    for (a, b) in [(e, e), (h, h)] {
        do {
            try stage(a, b)
            preconditionFailure("Mismatched runtime accepted")
        } catch is Failure {}
        precondition(!files.fileExists(atPath: marker.path))
    }
    try stage(h, e)
    let location = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .newlines)
    precondition(location.hasPrefix("/private/var/tmp/ProxySwitch.") && !files.fileExists(atPath: location))
    print("PASS TUN selection, stop, authorization script compilation, verified staging and cleanup")
}
