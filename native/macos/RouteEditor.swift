import SwiftUI

struct RouteDraft {
    var name: String
    var network: String
    var prefix: String
    var gateway: String

    init(_ rule: RouteRule? = nil) {
        name = rule?.name ?? ""
        network = rule?.address ?? ""
        prefix = rule.map { String($0.destination.dropFirst($0.address.count + 1)) } ?? "24"
        gateway = rule?.gateway ?? ""
    }

    // Handle pasting a complete CIDR into the network field without silently
    // replacing an invalid prefix with the default.
    mutating func setNetwork(_ text: String) {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        network = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        if parts.count == 2 { prefix = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var mask: String? {
        guard let bits = Int(prefix), String(bits) == prefix, (1...32).contains(bits) else { return nil }
        let value = UInt32.max << (32 - bits)
        return [24, 16, 8, 0].map { String((value >> $0) & 255) }.joined(separator: ".")
    }

    var rule: RouteRule? {
        try? RouteRule(destination: network + "/" + prefix,
                       gateway: gateway.trimmingCharacters(in: .whitespacesAndNewlines), name: name)
    }
}

struct RouteEditor: View {
    @ObservedObject var model: RouteModel
    let original: SavedRoute?
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RouteDraft
    @State private var error = ""
    @FocusState private var focus: Field?
    private enum Field { case network, prefix, gateway }

    init(model: RouteModel, original: SavedRoute?) {
        self.model = model
        self.original = original
        _draft = State(initialValue: RouteDraft(original?.rule))
    }

    private var duplicate: Bool {
        guard let rule = draft.rule else { return false }
        return model.settings.routes.contains { $0.id == rule.id && $0.id != original?.id }
    }

    private var state: RouteState {
        guard let rule = draft.rule else { return .unknown }
        return model.state(SavedRoute(rule: rule))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.branch").font(.title)
                    .foregroundStyle(ProxyTheme.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text(original == nil ? tr("新增路由") : tr("编辑路由")).font(.title2.bold())
                    Text(tr("为指定网段选择网关，其他流量保持不变。"))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("路由名称（选填）")).font(.headline)
                    TextField("", text: $draft.name).accessibilityLabel(tr("路由名称（选填）"))
                }
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("目标网段")).font(.headline)
                        TextField(tr("目标网段"), text: Binding(get: { draft.network }, set: { value in
                            draft.setNetwork(value)
                            if value.hasSuffix("/") { focus = .prefix }
                        }), prompt: Text(tr("例如") + " 192.168.27.0"))
                            .focused($focus, equals: .network)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("前缀长度")).font(.headline)
                        HStack(spacing: 4) {
                            Text("/").foregroundStyle(.secondary)
                            TextField("1–32", text: $draft.prefix).frame(width: 58)
                                .focused($focus, equals: .prefix).accessibilityLabel(tr("前缀长度"))
                            Stepper(tr("前缀长度"), value: Binding(
                                get: { min(32, max(1, Int(draft.prefix) ?? 24)) }, set: { draft.prefix = String($0) }
                            ), in: 1...32).labelsHidden()
                        }
                    }.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("网关")).font(.headline)
                    TextField(tr("网关"), text: $draft.gateway, prompt: Text(tr("例如") + " 192.168.1.2"))
                        .focused($focus, equals: .gateway)
                    Text(tr("如果另一台路由器通过 WAN 口接入当前局域网，请填写你为该 WAN 口手动设置的 IP 地址。"))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textFieldStyle(.roundedBorder).controlSize(.large)
            preview
            Divider()
            HStack {
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr("保存")) { save(enable: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.rule == nil || duplicate)
                Button(tr("保存并启用")) { save(enable: true) }
                    .buttonStyle(PillButtonStyle(primary: true))
                    .disabled(duplicate || state != .missing)
            }
            .buttonStyle(PillButtonStyle())
        }
        .tint(ProxyTheme.accent)
        .padding(24).frame(width: 498)
        .onAppear {
            focus = .network
            model.refresh(includeEmpty: true)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(draft.network.isEmpty ? tr("目标网段") : draft.network + "/" + draft.prefix)
                Image(systemName: "arrow.right").foregroundStyle(ProxyTheme.accent)
                Text(draft.gateway.isEmpty ? tr("网关") : draft.gateway)
            }.font(.headline.monospacedDigit()).lineLimit(1)
            Group {
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red)
                } else if duplicate {
                    Text(tr("目标网段重复。")).foregroundStyle(.red)
                } else if draft.mask == nil || (draft.rule == nil && !draft.network.isEmpty && !draft.gateway.isEmpty) {
                    Text(tr("请输入对齐的 IPv4 网段（/1–/32）和有效网关。")).foregroundStyle(.red)
                } else if state == .external || state == .conflict {
                    Text((state == .external ? tr("外部路由") : tr("冲突")) + " · " + tr("仅保存配置，不修改已有路由。"))
                } else {
                    Text(tr("子网掩码") + "  " + (draft.mask ?? "—")).monospacedDigit()
                }
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(ProxyTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func save(enable: Bool) {
        guard let rule = draft.rule, !duplicate, !model.busy, !enable || state == .missing else { return }
        do {
            var next = model.settings
            if let original {
                guard let index = next.routes.firstIndex(of: original), original.createdIn == nil else {
                    error = tr("请先停用路由。")
                    return
                }
                let samePath = original.id == rule.id && original.rule.gateway == rule.gateway
                next.routes[index] = SavedRoute(rule: rule, wanted: samePath && original.wanted)
            } else { next.routes.append(SavedRoute(rule: rule)) }
            try model.save(next)
            dismiss()
            if enable { model.apply([rule.id], enable: true) }
            else { model.refresh() }
        } catch { self.error = error.localizedDescription }
    }
}
