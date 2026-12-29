import Foundation
import ServiceManagement

private final class TestLoginItem: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var writes: [Bool] = []
    var failure = false
    var delayed = false

    func register() throws { try change(true) }
    func unregister() throws { try change(false) }

    private func change(_ enable: Bool) throws {
        writes.append(enable)
        if failure { throw Failure(message: "Login item change failed") }
        if !delayed { status = enable ? .enabled : .notRegistered }
    }
}

@MainActor func loginItemTests() async throws {
    let service = TestLoginItem()
    let model = LoginItemModel(service: service)
    var published: [SMAppService.Status] = []
    let observation = model.$status.dropFirst().sink { published.append($0) }
    defer { observation.cancel() }

    // A login switch click alone must publish before another control is touched.
    model.refresh()
    model.setEnabled(true)
    precondition(model.status == .enabled && published == [.enabled] && !model.updating)
    model.setEnabled(false)
    precondition(model.status == .notRegistered && published == [.enabled, .notRegistered])
    precondition(service.writes == [true, false])

    // Reopening Settings or returning from System Settings only reads the service.
    service.status = .requiresApproval
    model.refresh()
    model.setEnabled(true)
    precondition(model.status == .requiresApproval && service.writes.count == 2)
    service.status = .enabled
    model.refresh()
    model.setEnabled(true)
    precondition(model.status == .enabled && service.writes.count == 2)

    service.failure = true
    model.setEnabled(false)
    precondition(model.status == .enabled && model.error == "Login item change failed")
    precondition(!model.updating)
    model.error = ""
    service.failure = false

    // A delayed system update must reconcile without another click or duplicate write.
    service.delayed = true
    model.setEnabled(false)
    precondition(model.updating)
    model.setEnabled(false)
    precondition(service.writes.count == 4)
    service.status = .notRegistered
    for _ in 0..<100 where model.updating { try await Task.sleep(for: .milliseconds(10)) }
    precondition(!model.updating && model.status == .notRegistered && published.last == .notRegistered)
    print("PASS login switch publishes on/off immediately, handles approval, failure and delayed status")
}
