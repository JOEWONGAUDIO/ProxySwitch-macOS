import SwiftUI
import UniformTypeIdentifiers

struct RouteView: View {
    @ObservedObject var model: RouteModel
    @State private var selection = Set<String>()
    @State private var editing: SavedRoute?
    @State private var adding = false
    @State private var removal: SavedRoute?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                HStack {
                    Text(tr("静态路由")).font(.headline)
                    Text(String(model.settings.routes.count)).foregroundStyle(.secondary)
                    if model.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(IconButtonStyle())
                        .help(tr("刷新")).accessibilityLabel(tr("刷新"))
                    Button(tr("导入")) { importRoutes() }
                    Button(tr("导出")) { exportRoutes() }
                        .disabled(model.settings.routes.isEmpty)
                    Button(tr("新增路由"), systemImage: "plus") { adding = true }
                        .buttonStyle(PillButtonStyle(primary: true))
                }
                .buttonStyle(PillButtonStyle())
                .lineLimit(1).padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                Table(model.settings.routes, selection: $selection) {
                    TableColumn(tr("目标网段")) { route in
                        VStack(alignment: .leading, spacing: 2) {
                            if let name = route.rule.name { Text(name).fontWeight(.medium).lineLimit(1) }
                            Text(route.id).monospacedDigit()
                                .foregroundStyle(route.rule.name == nil ? Color.primary : .secondary)
                        }.padding(.vertical, 6)
                    }.width(min: 150, ideal: 195)
                    TableColumn(tr("网关")) { route in
                        Text(route.rule.gateway).monospacedDigit()
                    }.width(min: 120, ideal: 140)
                    TableColumn(tr("状态")) { route in
                        status(route)
                    }.width(min: 105, ideal: 125)
                    TableColumn("") { route in
                        controls(route)
                    }.width(134)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: false))
                .overlay {
                    if model.settings.routes.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.largeTitle).foregroundStyle(ProxyTheme.blue)
                            Text(tr("暂无静态路由")).font(.headline)
                            Text(tr("为指定网段选择网关，其他流量保持不变。")).foregroundStyle(.secondary)
                        }.allowsHitTesting(false)
                    }
                }
                Divider()
                HStack {
                    Text(selected.isEmpty ? tr("按住 ⌘ 可多选") : tr("已选择") + " \(selected.count)")
                        .font(.callout).foregroundStyle(.secondary)
                    Button(tr("启用")) { model.apply(selection, enable: true) }
                        .disabled(!selected.contains { model.state($0) == .missing })
                    Button(tr("停用")) { model.apply(selection, enable: false) }
                        .disabled(!selected.contains { model.state($0) == .managed || $0.wanted })
                    Spacer()
                    Button(tr("恢复路由") + " (\(model.missing.count))") {
                        model.apply(Set(model.missing.map(\.id)), enable: true)
                    }
                    .buttonStyle(PillButtonStyle(primary: !model.missing.isEmpty, compact: true))
                    .disabled(model.missing.isEmpty)
                }
                .buttonStyle(PillButtonStyle(compact: true))
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 16) {
                    Label(tr("何时检查路由"), systemImage: "clock.arrow.circlepath").font(.headline)
                    Toggle(tr("应用启动时"), isOn: preference(\.onLaunch))
                    Toggle(tr("Mac 唤醒后"), isOn: preference(\.onWake))
                    Toggle(tr("网络变化后"), isOn: preference(\.onNetwork))
                }.fixedSize(horizontal: false, vertical: true)
                Text(tr("如果之前启用的路由丢失，应用会提醒你手动恢复。恢复时需要系统授权。"))
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 4)
        }
        .disabled(model.busy)
        .onAppear { model.refresh() }
        .onReceive(model.$settings) { selection.formIntersection($0.routes.map(\.id)) }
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
        case .managed: Label(tr("已启用"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .external: Label(tr("外部路由"), systemImage: "lock").foregroundStyle(.secondary)
        case .conflict: Label(tr("冲突"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .missing:
            if route.wanted { Label(tr("待恢复"), systemImage: "clock.arrow.circlepath").foregroundStyle(.orange) }
            else { Label(tr("未启用"), systemImage: "circle").foregroundStyle(.secondary) }
        case .unknown: Text("—")
        }
    }

    private func controls(_ route: SavedRoute) -> some View {
        let state = model.state(route)
        return HStack(spacing: 9) {
            Toggle(tr("启用"), isOn: Binding(
                get: { state == .managed || state == .external },
                set: { model.apply([route.id], enable: $0) }))
                .toggleStyle(BlueSwitchStyle(showsLabel: false))
                .accessibilityLabel(tr("启用") + " " + route.id)
                .disabled(state != .managed && state != .missing)
            HStack(spacing: 6) {
                Button { editing = route } label: { Image(systemName: "pencil") }
                    .help(tr("编辑")).accessibilityLabel(tr("编辑") + " " + route.id)
                Button { removal = route } label: { Image(systemName: "trash") }
                    .help(tr("删除")).accessibilityLabel(tr("删除") + " " + route.id)
            }
            .buttonStyle(IconButtonStyle())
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
