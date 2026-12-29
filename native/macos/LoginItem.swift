import ServiceManagement
import SwiftUI

protocol LoginItemService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor final class LoginItemModel: ObservableObject {
    private let service: LoginItemService
    @Published private(set) var status: SMAppService.Status = .notRegistered
    @Published private(set) var updating = false
    @Published var error = ""

    init(service: LoginItemService = SMAppService.mainApp) {
        self.service = service
    }

    func refresh() {
        let current = service.status
        if status != current { status = current }
    }

    func setEnabled(_ enabled: Bool) {
        guard !updating else { return }
        refresh()
        guard enabled != (status == .enabled), status != .requiresApproval else { return }
        let previous = status
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            refresh()
            self.error = error.localizedDescription
            return
        }

        // SMAppService isn't observable. Publish the system's answer to SwiftUI
        // immediately, and only retry if macOS still reports the old state.
        refresh()
        guard status == previous else { return }
        updating = true
        Task {
            defer { updating = false }
            for delay in [50, 150, 300] {
                try? await Task.sleep(for: .milliseconds(delay))
                refresh()
                if status != previous { break }
            }
        }
    }
}

struct LoginItemToggle: View {
    @ObservedObject var model: LoginItemModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(tr("登录系统后自动启动程序"), isOn: Binding(
                get: { model.status == .enabled }, set: model.setEnabled))
                .toggleStyle(BlueSwitchStyle(busy: model.updating, alignTrailing: true))
                .disabled(model.status == .requiresApproval)
            if model.status == .requiresApproval {
                Button(tr("在系统设置中允许登录启动")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
                .buttonStyle(.link).font(.callout)
            }
        }
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .alert(tr("操作失败"), isPresented: Binding(get: { !model.error.isEmpty },
                                              set: { if !$0 { model.error = "" } })) {
            Button(tr("好"), role: .cancel) {}
        } message: { Text(model.error) }
    }
}
