import SwiftUI
import UniformTypeIdentifiers

struct RouteButton: View {
    @ObservedObject var routes: RouteModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(routes.reminder ? "● " + tr("恢复路由") : tr("静态路由")) {
            openWindow(id: "routes")
            NSApp.activate(ignoringOtherApps: true)
            routes.refresh()
        }
    }
}

struct RouteView: View {
    @ObservedObject var model: RouteModel
    @State private var selection = Set<String>()
    @State private var editing: SavedRoute?
    @State private var adding = false
    @State private var removal: SavedRoute?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("静态路由")).font(.title2.bold())
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.help(tr("刷新"))
                Menu {
                    Button(tr("导入")) { importRoutes() }
                    Button(tr("导出")) { exportRoutes() }.disabled(model.settings.routes.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }.fixedSize()
                Button(tr("新增路由"), systemImage: "plus") { adding = true }
            }
            Table(model.settings.routes, selection: $selection) {
                TableColumn(tr("目标网段")) { route in
                    Text(route.id).monospacedDigit()
                }.width(min: 145, ideal: 165)
                TableColumn(tr("网关")) { route in
                    Text(route.rule.gateway).monospacedDigit()
                }.width(min: 115, ideal: 130)
                TableColumn(tr("状态")) { route in
                    status(route)
                }.width(min: 105, ideal: 125)
                TableColumn("") { route in
                    controls(route)
                }.width(134)
            }
            .overlay {
                if model.settings.routes.isEmpty {
                    Text(tr("暂无静态路由")).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(tr("启用")) { model.apply(selection, enable: true) }
                    .disabled(!selected.contains { model.state($0) == .missing })
                Button(tr("停用")) { model.apply(selection, enable: false) }
                    .disabled(!selected.contains { model.state($0) == .managed || $0.wanted })
                Spacer()
                if !model.missing.isEmpty {
                    Button(tr("恢复路由") + " (\(model.missing.count))") {
                        model.apply(Set(model.missing.map(\.id)), enable: true)
                    }.buttonStyle(.borderedProminent)
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text(tr("提醒恢复")).font(.headline)
                Toggle(tr("启动时"), isOn: preference(\.onLaunch))
                Toggle(tr("唤醒后"), isOn: preference(\.onWake))
                Toggle(tr("网络变化后"), isOn: preference(\.onNetwork))
            }.fixedSize(horizontal: false, vertical: true)
            Text(tr("恢复需要手动确认和系统授权。外部路由不会被修改。"))
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(20).frame(minWidth: 660, minHeight: 380)
        .background { WindowMaterial().ignoresSafeArea().allowsHitTesting(false) }
        .disabled(model.busy)
        .onAppear { model.refresh() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if phase == .active { model.refresh() }
        }
        .sheet(isPresented: $adding) { RouteEditor(model: model, original: nil) }
        .sheet(item: $editing) { route in RouteEditor(model: model, original: route) }
        .confirmationDialog(tr("删除这条路由配置？"), isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { route in
                Button(tr("删除"), role: .destructive) {
                    model.update { $0.routes.removeAll { $0.id == route.id && $0.createdIn == nil } }
                    selection.remove(route.id)
                }
            }
        .alert(tr("操作失败"), isPresented: Binding(
            get: { !model.error.isEmpty }, set: { if !$0 { model.error = "" } })) {
                Button(tr("好"), role: .cancel) {}
            } message: { Text(model.error) }
    }

    private var selected: [SavedRoute] { model.settings.routes.filter { selection.contains($0.id) } }

    private func preference(_ key: WritableKeyPath<RouteSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.settings[keyPath: key] }, set: { value in
            model.update { $0[keyPath: key] = value }
        })
    }

    @ViewBuilder private func status(_ route: SavedRoute) -> some View {
        switch model.state(route) {
        case .managed: Text(tr("已启用")).foregroundStyle(.green)
        case .external: Text(tr("外部路由")).foregroundStyle(.secondary)
        case .conflict: Text(tr("冲突")).foregroundStyle(.orange)
        case .missing: Text(route.wanted ? tr("待恢复") : tr("未启用"))
        case .unknown: Text("—")
        }
    }

    private func controls(_ route: SavedRoute) -> some View {
        let state = model.state(route)
        return HStack(spacing: 12) {
            Toggle(tr("启用"), isOn: Binding(
                get: { state == .managed || state == .external },
                set: { model.apply([route.id], enable: $0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .disabled(state != .managed && state != .missing)
            HStack(spacing: 12) {
                Button { editing = route } label: { Image(systemName: "pencil") }.help(tr("编辑"))
                Button { removal = route } label: { Image(systemName: "trash") }.help(tr("删除"))
            }
            .buttonStyle(.borderless)
            .disabled(route.createdIn != nil)
            .help(route.createdIn == nil ? "" : tr("请先停用路由。"))
        }
    }

    private func importRoutes() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.update { try $0.merge(Data(contentsOf: url)) }
    }

    private func exportRoutes() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Static Routes.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.settings.export().write(to: url, options: .atomic) }
        catch { model.error = error.localizedDescription }
    }
}

private struct RouteEditor: View {
    @ObservedObject var model: RouteModel
    let original: SavedRoute?
    @Environment(\.dismiss) private var dismiss
    @State private var destination = ""
    @State private var gateway = ""
    @State private var error = ""

    var body: some View {
        Form {
            Text(original == nil ? tr("新增路由") : tr("编辑")).font(.title2.bold())
            TextField(tr("目标网段") + " (IPv4 CIDR)", text: $destination)
            TextField(tr("网关") + " (IPv4)", text: $gateway)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("确认")) { save() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 410).padding(24).onAppear {
            destination = original?.id ?? ""
            gateway = original?.rule.gateway ?? ""
        }
    }

    private func save() {
        do {
            let rule = try RouteRule(destination: destination.trimmingCharacters(in: .whitespacesAndNewlines),
                                     gateway: gateway.trimmingCharacters(in: .whitespacesAndNewlines))
            var next = model.settings
            if let original {
                guard let index = next.routes.firstIndex(of: original), original.createdIn == nil else { return }
                if rule != original.rule { next.routes[index] = SavedRoute(rule: rule) }
            } else { next.routes.append(SavedRoute(rule: rule)) }
            try model.save(next)
            model.refresh()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
