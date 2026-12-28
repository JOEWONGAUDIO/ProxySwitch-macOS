import SwiftUI
import SystemConfiguration

@MainActor final class RouteModel: ObservableObject {
    @Published private(set) var settings = RouteSettings()
    @Published private(set) var table: RouteTable?
    @Published private(set) var busy = false
    @Published private(set) var reminder = false
    @Published var error = ""

    private let file: URL
    private let readTable: @Sendable () throws -> RouteTable
    private let authorize: @Sendable ([RouteChange]) throws -> Set<String>
    private var storageAvailable = true
    private var reading: Task<Void, Never>?
    private var pendingReminder = false
    private var monitor: SCDynamicStore?
    private var wakeObserver: NSObjectProtocol?
    private var debounce: Task<Void, Never>?

    convenience init() {
        self.init(file: URL.applicationSupportDirectory.appendingPathComponent("Proxy Switch/routes.json"),
                  readTable: { try RouteTable.read() }, authorize: { try RouteChange.authorize($0) })
        watchNetwork()
    }

    init(file: URL, readTable: @escaping @Sendable () throws -> RouteTable,
         authorize: @escaping @Sendable ([RouteChange]) throws -> Set<String>) {
        self.file = file
        self.readTable = readTable
        self.authorize = authorize
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode(RouteSettings.self, from: Data(contentsOf: file))
                try saved.validate()
                settings = saved
            } catch {
                storageAvailable = false
                self.error = tr("读取本地配置失败。")
            }
        }
        refresh(remind: settings.onLaunch)
    }

    var missing: [SavedRoute] {
        settings.routes.filter { $0.wanted && state($0) == .missing }
    }

    func state(_ route: SavedRoute) -> RouteState {
        table?.state(route) ?? .unknown
    }

    func save(_ updated: RouteSettings) throws {
        guard storageAvailable else { throw Failure(message: tr("无法写入本地配置。")) }
        try updated.validate()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        settings = updated
        if missing.isEmpty || !(updated.onLaunch || updated.onWake || updated.onNetwork) { reminder = false }
    }

    func update(_ edit: (inout RouteSettings) throws -> Void) {
        guard !busy else { return }
        do {
            var next = settings
            try edit(&next)
            try save(next)
            refresh()
        } catch { self.error = error.localizedDescription }
    }

    private func accept(_ snapshot: RouteTable) {
        table = snapshot
        var next = settings
        // Discard stale receipts even if an identical route appears again later.
        for index in next.routes.indices where snapshot.state(next.routes[index]) != .managed {
            next.routes[index].createdIn = nil
        }
        if settings != next {
            settings = next
            do { try save(next) } catch { self.error = error.localizedDescription }
        }
        let enabled = settings.onLaunch || settings.onWake || settings.onNetwork
        reminder = enabled && (reminder || pendingReminder) && !missing.isEmpty
        pendingReminder = false
    }

    func refresh(remind: Bool = false, includeEmpty: Bool = false) {
        guard includeEmpty || !settings.routes.isEmpty else { return }
        pendingReminder = pendingReminder || remind
        guard !busy, reading == nil else { return }
        reading = Task { [readTable] in
            defer { if !Task.isCancelled { reading = nil } }
            do {
                let snapshot = try await Task.detached(operation: readTable).value
                if !Task.isCancelled { accept(snapshot) }
            } catch {
                guard !Task.isCancelled else { return }
                table = nil
                self.error = error.localizedDescription
            }
        }
    }

    func apply(_ ids: Set<String>, enable: Bool) {
        guard !busy, storageAvailable, !ids.isEmpty else { return }
        reading?.cancel()
        reading = nil
        busy = true
        Task { [readTable, authorize] in
            defer {
                busy = false
                if pendingReminder || !error.isEmpty { refresh() }
            }
            do {
                let before = try await Task.detached(operation: readTable).value
                accept(before)
                let selected = settings.routes.filter { ids.contains($0.id) }
                let changes = selected.compactMap { before.change($0, enable: enable) }
                var successes = Set<String>()
                if !changes.isEmpty {
                    try save(settings)
                    successes = try await Task.detached { try authorize(changes) }.value
                }
                var next = settings
                for i in next.routes.indices where ids.contains(next.routes[i].id) {
                    let route = next.routes[i]
                    if successes.contains(route.id) {
                        next.routes[i].createdIn = enable ? before.boot : nil
                        next.routes[i].wanted = enable
                    } else if !enable && before.state(route) != .managed {
                        // Stop requesting restoration without touching an external route.
                        next.routes[i].wanted = false
                    }
                }
                // Retain successful operations in memory even if persistence fails.
                settings = next
                try save(next)
                let after = try await Task.detached(operation: readTable).value
                accept(after)
                let failed = changes.filter { change in
                    guard successes.contains(change.rule.id),
                          let route = settings.routes.first(where: { $0.id == change.rule.id }) else { return true }
                    return state(route) != (enable ? .managed : .missing)
                }
                if !failed.isEmpty {
                    error = tr("操作失败") + "\n" + failed.map { $0.rule.id }.joined(separator: "\n")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func scheduleCheck() {
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { refresh(remind: true) }
        }
    }

    deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let monitor { SCDynamicStoreSetDispatchQueue(monitor, nil) }
    }

    private func watchNetwork() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                if self?.settings.onWake == true { self?.scheduleCheck() }
            }
        }
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        monitor = SCDynamicStoreCreate(nil, "Proxy Switch Routes" as CFString, { _, _, info in
            guard let info else { return }
            let model = Unmanaged<RouteModel>.fromOpaque(info).takeUnretainedValue()
            DispatchQueue.main.async {
                if model.settings.onNetwork { model.scheduleCheck() }
            }
        }, &context)
        if let monitor {
            SCDynamicStoreSetNotificationKeys(monitor, ["State:/Network/Global/IPv4"] as CFArray,
                                              ["State:/Network/Interface/.*/IPv4"] as CFArray)
            SCDynamicStoreSetDispatchQueue(monitor, .main)
        }
    }
}
