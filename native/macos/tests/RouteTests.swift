import Foundation
import os

private let boot = UUID().uuidString
private let header = """
Destination Gateway Flags Netif Expire
default 192.168.2.1 UGScg en0
192.168.2 link#4 UCS en0
"""
private let marked = "192.168.27 192.168.2.2 UGS12c en0"
private let external = "192.168.27 192.168.2.2 UGSc en0"
private let example = try! RouteRule(destination: "192.168.27.0/24", gateway: "192.168.2.2")
private let host = try! RouteRule(destination: "203.0.113.4/32", gateway: "192.168.2.2")

private func snapshot(_ rows: String = "") -> RouteTable {
    try! RouteTable(output: header + "\n" + rows, boot: boot)
}

private func validation() throws {
    for destination in ["default", "0.0.0.0/0", "0.0.0.0/1", "10.0.0.0/0", "10.0.0.1/24",
                        "10.0.0.0/33", "10.0.0.0/-1", "10.0.0.0/08", "10.0.0.0/8;id",
                        "010.0.0.0/8", "10/8", "::/0", "127.0.0.1/32", "224.0.0.0/4"] {
        precondition((try? RouteRule(destination: destination, gateway: example.gateway)) == nil)
    }
    for gateway in ["0.0.0.0", "127.0.0.1", "255.255.255.255", "10.0.0.1\nid", "1.2.3.4;id", "localhost"] {
        precondition((try? RouteRule(destination: example.id, gateway: gateway)) == nil)
    }
    let original = RouteSettings(routes: [SavedRoute(rule: example, wanted: true, createdIn: boot)], onWake: true)
    let data = try original.export()
    let text = String(decoding: data, as: UTF8.self)
    precondition(!text.contains(boot) && !text.contains("wanted") && !text.contains("onWake"))
    var imported = RouteSettings()
    try imported.merge(data)
    precondition(imported == RouteSettings(routes: [SavedRoute(rule: example)]))
    let duplicate = try JSONEncoder().encode([host, example])
    precondition((try? imported.merge(duplicate)) == nil && imported.routes.count == 1)
    let forged = #"[{"destination":"203.0.113.4/32","gateway":"192.168.2.2","wanted":true,"createdIn":"fake"}]"#
    try imported.merge(Data(forged.utf8))
    precondition(imported.routes.last == SavedRoute(rule: host))
    let invalid = forged.replacingOccurrences(of: host.id, with: "0.0.0.0/0")
    precondition((try? imported.merge(Data(invalid.utf8))) == nil)
    let legacy = try JSONDecoder().decode(Store.self, from: Data(#"{"profiles":[],"settings":{"language":"zh"}}"#.utf8))
    precondition(legacy.settings?.language == "zh")
    print("PASS validation, atomic import, export, legacy proxies")
}

private func editor() throws {
    var draft = RouteDraft()
    precondition(draft.network.isEmpty && draft.gateway.isEmpty && draft.rule == nil)
    draft.setNetwork("")
    precondition(draft.rule == nil)
    draft.setNetwork("  192.168.27.0/24  ")
    draft.gateway = " 192.168.2.2 "
    precondition(draft.rule == example && draft.mask == "255.255.255.0")
    draft.setNetwork("0.0.0.0/0")
    precondition(draft.rule == nil && draft.mask == nil)
    draft.setNetwork("192.168.27.0/24/8")
    precondition(draft.rule == nil)
    draft.setNetwork("192.168.27.42/24")
    precondition(draft.rule == nil)
    draft.prefix = "32"
    precondition(draft.mask == "255.255.255.255")
    draft.name = "  Lab $(id)  "
    let named = try JSONEncoder().encode([draft.rule!])
    var settings = RouteSettings()
    try settings.merge(named)
    let saved = settings.routes[0]
    precondition(saved.rule.name == "Lab $(id)" && RouteDraft(saved.rule).rule == draft.rule)
    let command = try snapshot().change(saved, enable: true)!.command(index: 0)
    precondition(!command.contains("Lab") && !command.contains("$(id)"))
    print("PASS route editor, CIDR paste, mask, optional name and safe command")
}

private func ownership() throws {
    let saved = SavedRoute(rule: example, wanted: true, createdIn: boot)
    precondition(snapshot().state(saved) == .missing)
    precondition(snapshot(marked).state(saved) == .managed)
    precondition(snapshot(marked).state(SavedRoute(rule: example)) == .external)
    precondition(snapshot(marked).state(SavedRoute(rule: example, createdIn: UUID().uuidString)) == .external)
    precondition(snapshot(external).state(saved) == .external)
    precondition(snapshot("192.168.27 192.168.2.3 UGSc en0").state(saved) == .conflict)
    precondition(snapshot("192.168.27/25 192.168.2.2 UGSc en0").state(saved) == .missing)
    precondition(RouteTable.cidr("10") == "10.0.0.0/8")
    precondition(RouteTable.cidr("172.16") == "172.16.0.0/16")
    precondition(RouteTable.cidr("10.1.2/23") == "10.1.2.0/23")
    precondition(RouteTable.cidr("203.0.113.4") == host.id)
    precondition((try? RouteTable(output: "unreadable", boot: boot)) == nil)
    for row in [external, marked + "\n" + external, "192.168.27 192.168.2.2 UGS12I en0",
                "192.168.27 192.168.2.2 UGS12B en0", "192.168.27 link#4 UCS en0"] {
        precondition(snapshot(row).change(saved, enable: true) == nil)
        precondition(snapshot(row).change(saved, enable: false) == nil)
    }
    print("PASS exact prefixes, conflicts, ownership and reboot")
}

// Run the production shell logic unprivileged, replacing both system commands with fixtures.
private func commands() throws {
    let route = SavedRoute(rule: example, createdIn: boot)
    let add = snapshot().change(route, enable: true)!
    let addHost = snapshot().change(SavedRoute(rule: host), enable: true)!
    let delete = snapshot(marked).change(route, enable: false)!
    let hostLine = try addHost.command(index: 1)
    precondition(hostLine == "apply 1 add host 203.0.113.4 192.168.2.2 203.0.113.4")
    let addLine = try add.command(index: 0)
    precondition(addLine == "apply 0 add net 192.168.27.0/24 192.168.2.2 192.168.27.0")
    let unsafe = snapshot(marked + ";id").change(route, enable: false)!
    precondition((try? unsafe.command(index: 0)) == nil)
    let program = try RouteChange.program([add, addHost, delete])
        .replacingOccurrences(of: "/sbin/route", with: "mock_route")
        .replacingOccurrences(of: "/usr/sbin/netstat", with: "mock_table")
    precondition(!program.contains("/sbin/") && !program.contains("default"))
    for row in [marked, external, "192.168.27 192.168.2.3 UGS12c en0"] {
        let mocks = """
        mock_table() { echo '\(row)'; }
        mock_route() {
            case "$2 $3 $4 $5 $6 $7" in
                "add -net 192.168.27.0/24 192.168.2.2 -proto1 -proto2") echo "add net 192.168.27.0: gateway $5" ;;
                "add -host 203.0.113.4 192.168.2.2 -proto1 -proto2") echo "add host $4: gateway $5: File exists" ;;
                "delete -net 192.168.27.0/24 192.168.2.2  ") echo "delete net 192.168.27.0: gateway $5" ;;
                *) return 1 ;;
            esac
        }
        """
        let output = try SystemCommand.run("/bin/sh", ["-c", mocks + "\n" + program])
        precondition(output == (row == marked ? "0\n2\n" : "0\n"))
    }
    print("PASS simulated add, duplicate, delete and replacement during authorization")
}

@MainActor private func lifecycle() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("routes.json")
    let model = RouteModel(file: file, readTable: { snapshot() }, authorize: { _ in
        throw Failure(message: "cancelled")
    })
    let settings = RouteSettings(routes: [SavedRoute(rule: example), SavedRoute(rule: host)], onLaunch: true)
    try model.save(settings)
    model.apply([example.id], enable: true)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(model.error == "cancelled" && model.settings == settings)

    let table = OSAllocatedUnfairLock(initialState: snapshot())
    let batch = RouteModel(file: file, readTable: { table.withLock { $0 } }, authorize: { changes in
        precondition(changes.count == 2)
        table.withLock { $0 = snapshot(marked) }
        return [example.id]
    })
    batch.apply([example.id, host.id], enable: true)
    while batch.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(batch.error.contains(host.id))
    precondition(batch.state(batch.settings.routes[0]) == .managed && !batch.settings.routes[1].wanted)

    let restored = RouteModel(file: file, readTable: { snapshot() }, authorize: { _ in
        fatalError("Background checks must never prompt or mutate")
    })
    for _ in 0..<100 where !restored.reminder { try await Task.sleep(for: .milliseconds(10)) }
    precondition(restored.reminder && restored.missing.map(\.id) == [example.id])
    precondition(restored.settings.routes[0].createdIn == nil)
    restored.apply([example.id], enable: false)
    while restored.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(restored.missing.isEmpty && !restored.reminder)
    let managed = SavedRoute(rule: example, wanted: true, createdIn: boot)
    let removal = RouteModel(file: file, readTable: { table.withLock { $0 } }, authorize: { changes in
        precondition(changes.count == 1 && changes[0].removing != nil)
        table.withLock { $0 = snapshot() }
        return [example.id]
    })
    try removal.save(RouteSettings(routes: [managed]))
    removal.apply([example.id], enable: false)
    while removal.busy { try await Task.sleep(for: .milliseconds(10)) }
    precondition(removal.settings.routes == [SavedRoute(rule: example)] && removal.error.isEmpty)
    print("PASS cancellation, partial batch, persistence, launch reminder, opt-out and disable")
}

@main struct RouteTests {
    static func main() async throws {
        try validation()
        try editor()
        try ownership()
        try commands()
        try tunUpstreamTests()
        try tunPolicyTests()
        try tunSessionTests()
        try await loginItemTests()
        try await lifecycle()
        let live = try RouteTable.read()
        print("PASS read-only macOS snapshot. Example state:", live.state(SavedRoute(rule: example)))
    }
}
