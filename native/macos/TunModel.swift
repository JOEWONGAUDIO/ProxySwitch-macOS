import SwiftUI

extension Model {
    var tunOn: Bool {
        if case .active = tunState { return true }
        return false
    }
    var tunBusy: Bool { tunState == .starting || tunState == .stopping }
    var tunFailed: Bool {
        guard case .off(let issue?) = tunState else { return false }
        return issue != .select && issue != .cancelled
    }
    var tunStatus: String {
        switch tunState {
        case .starting: return tr("正在连接…")
        case .active: return tr("TUN 已启用")
        case .stopping: return tr("正在停止…")
        case .off: return tunFailed ? tr("连接失败") : tr(enabled ? "系统代理" : "直连")
        }
    }
    var tunHint: String {
        switch tunState {
        case .active(true): return tr("局域网和已有静态路由保持直连。UDP 需要上游 SOCKS5 支持。")
        case .active(false): return tr("HTTP 代理仅支持 TCP。局域网和已有静态路由保持直连。")
        case .off(.select): return tr("请先选择一个代理，再开启 TUN 模式。")
        case .off(.profile): return tr("TUN 需要有效的 IPv4 代理地址、端口和协议。")
        case .off(.upstream): return tr("无法连接代理，请检查地址、端口和认证信息。")
        case .off(.conflict): return tr("网络路由存在冲突，请关闭其他 VPN 后重试。")
        case .off(.adapter): return tr("无法启动虚拟网卡，请检查系统权限或其他 VPN。")
        case .off(.component): return tr("找不到 TUN 组件或校验失败，请重新安装完整版本。")
        case .off(.cancelled): return tr("TUN 授权已取消。")
        case .off(.loop): return tr("无法识别本机代理进程，已停止 TUN 以避免流量循环。")
        case .off(.interrupted): return tr("TUN 已停止，系统代理设置未变。")
        default: return ""
        }
    }

    private var activeProfile: Profile? {
        enabled ? store.profiles.first { $0.id == selected } : nil
    }

    func synchronizeTun() {
        guard let session = tunSession, tunState != .stopping else { return }
        if session.select(activeProfile) {
            tunState = activeProfile == nil ? .stopping : .starting
        }
    }

    func toggleTun() {
        guard !busy, !tunBusy else { return }
        if let session = tunSession {
            tunState = .stopping
            session.select(nil)
            return
        }
        guard let profile = activeProfile else { tunState = .off(.select); return }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= RuntimePins.minimumOS else {
            tunState = .off(.component)
            return
        }

        let session = TunSession(profile)
        tunSession = session
        tunState = .starting
        let update: @MainActor @Sendable (TunState) -> Void = { [weak self] state in
            guard let self, self.tunSession === session else { return }
            if case .off = state {
                self.tunSession = nil
                self.tunState = self.tunState == .stopping ? .off(nil) : state
            } else if self.tunState != .stopping { self.tunState = state }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try session.run { state in DispatchQueue.main.async { update(state) } }
                DispatchQueue.main.async { update(.off(nil)) }
            } catch {
                let issue = error as? TunIssue ?? .interrupted
                DispatchQueue.main.async { update(.off(issue)) }
            }
        }
    }
}
