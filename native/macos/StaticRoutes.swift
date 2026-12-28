import Foundation

/// Only canonical, validated numbers can reach the privileged command.
struct RouteRule: Codable, Hashable, Identifiable {
    let name: String?
    let destination: String
    let gateway: String
    var id: String { destination }

    private static func ipv4(_ text: String) -> UInt32? {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        var value: UInt32 = 0
        for field in fields {
            guard let byte = UInt8(field), String(byte) == field else { return nil }
            value = (value << 8) | UInt32(byte)
        }
        let first = value >> 24
        guard (1...223).contains(first), first != 127 else { return nil }
        return value
    }

    init(destination: String, gateway: String, name: String? = nil) throws {
        let parts = destination.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let network = Self.ipv4(String(parts[0])),
              let prefix = Int(parts[1]), (1...32).contains(prefix), String(prefix) == parts[1],
              network & (UInt32.max >> prefix) == 0,
              let nextHop = Self.ipv4(gateway), nextHop != network else {
            throw Failure(message: tr("请输入对齐的 IPv4 网段（/1–/32）和有效网关。"))
        }
        let label = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.name = label.isEmpty ? nil : label
        self.destination = destination
        self.gateway = gateway
    }

    private enum CodingKeys: CodingKey { case destination, gateway, name }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(destination: values.decode(String.self, forKey: .destination),
                      gateway: values.decode(String.self, forKey: .gateway),
                      name: values.decodeIfPresent(String.self, forKey: .name))
    }

    var host: Bool { destination.hasSuffix("/32") }
    var address: String { String(destination.prefix { $0 != "/" }) }
}

struct SavedRoute: Codable, Identifiable, Equatable {
    let rule: RouteRule
    var id: String { rule.id }
    var wanted = false
    // Never imported or exported. Only set after a successful add in this boot.
    var createdIn: String?
}

struct RouteSettings: Codable, Equatable {
    var routes: [SavedRoute] = []
    var onLaunch = false
    var onWake = false
    var onNetwork = false

    func validate() throws {
        guard Set(routes.map(\.id)).count == routes.count else {
            throw Failure(message: tr("目标网段重复。"))
        }
    }

    mutating func merge(_ data: Data) throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: data)
        var next = self
        next.routes += rules.map { SavedRoute(rule: $0) }
        try next.validate()
        self = next
    }

    func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(routes.map(\.rule))
    }
}

enum RouteState: Equatable {
    case missing, managed, external, conflict, unknown
}

struct RouteTable {
    struct Entry {
        let rawDestination: String
        let gateway: String
        let flags: String
        let interface: String
        var marked: Bool {
            "UGS12".allSatisfy(flags.contains) && !flags.contains(where: "IRBWMD".contains)
        }
    }

    let boot: String
    private var entries: [String: [Entry]] = [:]

    // Darwin netstat abbreviates classful networks (e.g. 10, 172.16, 192.0.2).
    static func cidr(_ token: String) -> String? {
        let parts = token.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { return nil }
        let bytes = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(bytes.count), bytes.allSatisfy({ UInt8($0).map(String.init) == String($0) }) else { return nil }
        let length = parts.count == 2 ? String(parts[1]) : String(bytes.count * 8)
        let address = String(parts[0]) + String(repeating: ".0", count: 4 - bytes.count)
        return address + "/" + length
    }

    init(output: String, boot: String) throws {
        guard UUID(uuidString: boot) != nil, output.contains("Destination"), output.contains("Gateway") else {
            throw Failure(message: tr("无法读取路由表。"))
        }
        self.boot = boot
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 4, let id = Self.cidr(fields[0]) else { continue }
            entries[id, default: []].append(Entry(rawDestination: fields[0], gateway: fields[1],
                                                   flags: fields[2], interface: fields[3]))
        }
    }

    static func read() throws -> RouteTable {
        let boot = try SystemCommand.run("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])
        let table = try SystemCommand.run("/usr/sbin/netstat", ["-rnW", "-f", "inet"])
        return try RouteTable(output: table, boot: boot.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func state(_ route: SavedRoute) -> RouteState {
        guard let rows = entries[route.id] else { return .missing }
        let global = rows.filter { !$0.flags.contains("I") }
        guard global.count == 1, let row = global.first, row.gateway == route.rule.gateway,
              row.flags.contains("U"), row.flags.contains("G"),
              !row.flags.contains(where: "RB".contains) else { return .conflict }
        return row.marked && route.createdIn == boot ? .managed : .external
    }

    func change(_ route: SavedRoute, enable: Bool) -> RouteChange? {
        switch (enable, state(route)) {
        case (true, .missing): return RouteChange(rule: route.rule, removing: nil)
        case (false, .managed):
            guard let row = entries[route.id]?.first(where: { $0.marked }) else { return nil }
            return RouteChange(rule: route.rule, removing: row)
        default: return nil
        }
    }
}

struct RouteChange {
    let rule: RouteRule
    let removing: RouteTable.Entry?

    // Re-check the exact kernel row AFTER the authorization dialog. Never change
    // an existing route. A failed add (including EEXIST) cannot grant ownership.
    static let script = """
    export LC_ALL=C
    apply() {
        index=$1
        action=$2
        kind=$3
        target=$4
        gateway=$5
        address=$6
        if [ "$action" = delete ]; then
            /usr/sbin/netstat -rnW -f inet | /usr/bin/awk -v d="$7" -v g="$gateway" -v f="$8" -v i="$9" '
                $1 == d && $3 !~ /I/ { n++; if ($2 == g && $3 == f && $4 == i) ok=1 }
                END { exit !(ok && n == 1) }' || return 1
            result=$(/sbin/route -n delete "-$kind" "$target" "$gateway" 2>&1) || return 1
        else
            result=$(/sbin/route -n add "-$kind" "$target" "$gateway" -proto1 -proto2 2>&1) || return 1
        fi
        # Darwin route can print an error even with a zero exit status.
        case "$result" in
            "$action $kind $address: gateway $gateway"|"$action $kind $target: gateway $gateway") echo "$index" ;;
        esac
    }
    """

    func command(index: Int) throws -> String {
        let target = rule.host ? "host " + rule.address : "net " + rule.destination
        let args = target + " " + rule.gateway + " " + rule.address
        if let row = removing {
            // Kernel data is untrusted too. No arbitrary text in the shell program.
            guard row.marked, row.gateway == rule.gateway,
                  RouteTable.cidr(row.rawDestination) == rule.id,
                  [row.rawDestination, row.flags, row.interface].allSatisfy({
                      !$0.isEmpty && $0.utf8.allSatisfy { byte in
                          (48...57).contains(byte) || (65...90).contains(byte) ||
                          (97...122).contains(byte) || [46, 47, 95, 45].contains(byte)
                      }
                  }) else { throw Failure(message: tr("无法读取路由表。")) }
            return "apply \(index) delete \(args) \(row.rawDestination) \(row.flags) \(row.interface)"
        }
        return "apply \(index) add \(args)"
    }

    static func program(_ changes: [RouteChange]) throws -> String {
        let lines = try changes.enumerated().map { try $1.command(index: $0) }
        return ([script] + lines + ["exit 0"]).joined(separator: "\n")
    }

    static func authorize(_ changes: [RouteChange]) throws -> Set<String> {
        let appleScript = """
        on run argv
            do shell script (item 1 of argv) with administrator privileges without altering line endings
        end run
        """
        let output = try SystemCommand.run("/usr/bin/osascript", ["-e", appleScript, program(changes)])
        let successes = Set(output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) })
        return Set(changes.enumerated().compactMap { successes.contains($0) ? $1.rule.id : nil })
    }
}
