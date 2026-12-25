import Foundation
import UIKit
import NetworkExtension

/// 主 App：负责配置、启停 VPN 隧道扩展、查看日志
/// 定时任务运行在 CrossAppTunnel.appex 独立进程中，划掉主 App 不受影响
/// 配置经 providerConfiguration 下发，日志经 Keychain / HTTP 端点回传，不依赖 App Group
final class BackgroundProbe: NSObject {
    static let shared = BackgroundProbe()

    private let store = ProbeStore.shared
    /// 从实际安装的 .appex 读取真实 Bundle ID，避免全能签重签改写扩展 ID 后对不上
    private let tunnelBundleID: String = {
        let plugins = Bundle.main.bundleURL.appendingPathComponent("PlugIns")
        if let items = try? FileManager.default.contentsOfDirectory(atPath: plugins.path),
           let appex = items.first(where: { $0.hasSuffix(".appex") }),
           let info = NSDictionary(contentsOfFile: plugins.appendingPathComponent(appex)
            .appendingPathComponent("Info.plist").path),
           let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty {
            return bid
        }
        return "com.example.crossapp.tunnel"
    }()
    private var manager: NETunnelProviderManager?

    private(set) var vpnStatus: NEVPNStatus = .invalid
    private(set) var tunnelError: String = ""
    private(set) var launchCount: Int = 0
    private(set) var lastGapDescription: String = "—"
    let pid = getpid()

    private var cfg: ProbeConfig { store.loadConfig() }

    var targetURLString: String { cfg.targetURL }
    var intervalSeconds: Int { cfg.interval }
    var totalCount: Int { cfg.count }
    var startAt: Date? { cfg.startAt.map { Date(timeIntervalSince1970: $0) } }
    var logEndpoint: String { cfg.logEndpoint }
    var attachProbeParams: Bool { cfg.attachProbeParams }
    var startNow: Bool { cfg.startNow }
    var channelDescription: String { store.logChannelDescription }

    override init() {
        super.init()
        loadLaunchInfo()
        NotificationCenter.default.addObserver(self, selector: #selector(vpnStatusChanged),
                                               name: .NEVPNStatusDidChange, object: nil)
        reloadTunnelManager()
    }

    func start() {
        // 初始化已在 init 完成
    }

    private func loadLaunchInfo() {
        let ud = UserDefaults.standard
        launchCount = (ud.object(forKey: "probe.appLaunchCount") as? Int ?? 0) + 1
        ud.set(launchCount, forKey: "probe.appLaunchCount")
        lastGapDescription = detectGap()
        store.appendLine("主App", "BOOT", "主 App 启动 #\(launchCount) | \(lastGapDescription)")
        store.appendLine("主App", "SHARE", "日志通道 \(channelDescription)")
        store.appendLine("主App", "SHARE", "App Group 探测: \(store.groupProbeDiagnostics())")
        store.appendLine("主App", "SHARE", store.signingDiagnostics())
        store.appendLine("主App", "SHARE", "扩展 Bundle ID: \(tunnelBundleID) | Build 9 (AppGroup 30909e + NSFileCoordinator)")
    }

    private func detectGap() -> String {
        let lines = store.fullLogText().split(separator: "\n")
        guard let last = lines.last else { return "首次安装" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        guard let t = f.date(from: String(last.prefix(8))) else { return "首次安装" }
        let now = Date()
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .second], from: t)
        var candidate = cal.date(bySettingHour: comps.hour ?? 0, minute: comps.minute ?? 0, second: comps.second ?? 0, of: now) ?? now
        if candidate > now { candidate = candidate.addingTimeInterval(-86400) }
        let gap = Int(now.timeIntervalSince(candidate))
        if gap > 20 {
            return "距上次日志约 \(gap) 秒（空白期无日志 → 主 App 曾被关闭）"
        }
        return "距上次日志约 \(gap) 秒（日志连续）"
    }

    // MARK: - 隧道管理

    private func reloadTunnelManager() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self = self else { return }
            if let error = error {
                self.store.appendLine("主App", "ERR", "读取 VPN 配置失败 | \(error.localizedDescription)")
                return
            }
            // 严格按扩展 Bundle ID 匹配，绝不误用圈×等其他 App 的 VPN 配置
            self.manager = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.tunnelBundleID
            }) ?? NETunnelProviderManager()
            self.vpnStatus = self.manager?.connection.status ?? .invalid
            self.store.appendLine("主App", "LIFE", "当前后台常驻状态: \(self.statusText())")
            self.logInstalledVPNs(managers ?? [])
        }
    }

    private func logInstalledVPNs(_ managers: [NETunnelProviderManager]) {
        guard !managers.isEmpty else {
            store.appendLine("主App", "SHARE", "系统 VPN 配置清单: （空）")
            return
        }
        let desc = managers.map { m in
            let bid = (m.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier ?? "系统内置"
            return "\(bid) [enabled=\(m.isEnabled), status=\(m.connection.status.rawValue)]"
        }.joined(separator: " | ")
        store.appendLine("主App", "SHARE", "系统 VPN 配置清单: \(desc)")
    }

    /// 保存定时配置并启动/重启常驻扩展
    func applyAndStart(url: String, interval: Int, count: Int, startNow: Bool, startAt date: Date?,
                       logEndpoint: String, attachProbeParams: Bool) {
        var c = store.loadConfig()
        c.targetURL = url
        c.interval = interval
        c.count = count
        c.startNow = startNow
        c.startAt = startNow ? nil : date?.timeIntervalSince1970
        c.logEndpoint = logEndpoint
        c.attachProbeParams = attachProbeParams
        c.version += 1
        store.saveConfig(c)

        let startText = startNow ? "立即" : date.map { store.timeString($0) } ?? "立即"
        store.appendLine("主App", "LIFE",
                         "保存配置 | 开始 \(startText) | 每 \(c.interval) 秒 | 共 \(c.count) 次 | \(c.targetURL)")
        // 扩展只在 startTunnel 时读取 providerConfiguration；已连接时先停再启才能应用新配置
        let st = manager?.connection.status ?? .invalid
        if st == .connected || st == .connecting || st == .reasserting {
            store.appendLine("主App", "LIFE", "隧道已在运行，先停止以让扩展加载新配置")
            manager?.connection.stopVPNTunnel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.startTunnel(config: c)
            }
        } else {
            startTunnel(config: c)
        }
    }

    func startTunnel(config c: ProbeConfig? = nil) {
        let cfgToApply = c ?? store.loadConfig()
        let mgr = manager ?? NETunnelProviderManager()
        manager = mgr
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = tunnelBundleID
        proto.serverAddress = "127.0.0.1"
        proto.providerConfiguration = cfgToApply.toProviderConfiguration()
        mgr.protocolConfiguration = proto
        mgr.localizedDescription = "CrossApp 后台定时"
        mgr.isEnabled = true

        store.appendLine("主App", "LIFE", "正在启用后台常驻（隧道扩展 \(tunnelBundleID) | 旧状态 enabled=\(mgr.isEnabled) status=\(mgr.connection.status.rawValue)）")
        mgr.saveToPreferences { [weak self] saveError in
            guard let self = self else { return }
            if let saveError = saveError {
                let msg = "保存 VPN 配置失败 | \(saveError.localizedDescription)"
                self.tunnelError = msg
                self.store.appendLine("主App", "ERR", msg)
                return
            }
            mgr.loadFromPreferences { loadError in
                if let loadError = loadError {
                    let msg = "重载 VPN 配置失败 | \(loadError.localizedDescription)"
                    self.tunnelError = msg
                    self.store.appendLine("主App", "ERR", msg)
                    return
                }
                do {
                    try mgr.connection.startVPNTunnel()
                    self.tunnelError = ""
                    // 4 秒后仍未连接 → 输出可定位的诊断信息
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                        guard let self = self, self.manager === mgr else { return }
                        if mgr.connection.status != .connected {
                            let msg = "启动 4 秒后仍未连接（\(self.statusText())）| 检查: ①圈×等企业 VPN 是否已关闭 ②全能签是否对 .appex 重签并保留 packet-tunnel-provider ③扩展是否启动即崩溃"
                            self.tunnelError = msg
                            self.store.appendLine("主App", "ERR", msg)
                            NETunnelProviderManager.loadAllFromPreferences { ms, _ in
                                self.logInstalledVPNs(ms ?? [])
                            }
                        }
                    }
                } catch {
                    let msg = "启动隧道失败 | \(error.localizedDescription) | 证书可能不含 packet-tunnel-provider 权限"
                    self.tunnelError = msg
                    self.store.appendLine("主App", "ERR", msg)
                }
            }
        }
    }

    func stopTunnel() {
        manager?.connection.stopVPNTunnel()
        store.appendLine("主App", "LIFE", "已请求停止后台常驻")
    }

    /// 删除卡死的 VPN 配置（例如 enabled=true 但 status=1 长期连不上）
    func resetTunnelConfig() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self = self else { return }
            let targets = (managers ?? []).filter {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.tunnelBundleID
            }
            guard !targets.isEmpty else {
                self.store.appendLine("主App", "LIFE", "没有已保存的 VPN 配置需要重置")
                return
            }
            for m in targets {
                m.connection.stopVPNTunnel()
                m.removeFromPreferences { err in
                    if let err = err {
                        self.store.appendLine("主App", "ERR", "删除 VPN 配置失败 | \(err.localizedDescription)")
                    }
                }
            }
            self.manager = NETunnelProviderManager()
            self.vpnStatus = .invalid
            self.tunnelError = ""
            self.store.appendLine("主App", "LIFE", "已删除旧 VPN 配置，请重新点「保存并启用后台常驻」")
        }
    }

    @objc private func vpnStatusChanged() {
        let status = manager?.connection.status ?? .invalid
        if status != vpnStatus {
            vpnStatus = status
            store.appendLine("主App", "LIFE", "后台常驻状态变化: \(statusText())")
        }
    }

    func statusText() -> String {
        switch vpnStatus {
        case .connected: return "运行中（隧道扩展独立常驻）"
        case .connecting: return "连接中…"
        case .reasserting: return "重连中…"
        case .disconnecting: return "停止中…"
        case .disconnected, .invalid: return "未启用"
        @unknown default: return "状态 \(vpnStatus.rawValue)"
        }
    }

    // MARK: - 手动访问 / 远端日志

    func runOnceManually() {
        guard let url = URL(string: targetURLString) else {
            store.appendLine("主App", "ERR", "网址无效 | \(targetURLString)")
            return
        }
        let started = Date()
        store.appendLine("主App", "MANUAL", "手动开始 | GET \(url.absoluteString)")
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let cfgSession = URLSessionConfiguration.ephemeral
        cfgSession.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfgSession.urlCache = nil
        let session = URLSession(configuration: cfgSession)
        session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error = error {
                self.store.appendLine("主App", "ERR", "手动失败 | \(error.localizedDescription) | \(ms)ms")
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bytes = data?.count ?? 0
                self.store.appendLine("主App", "MANUAL", "手动完成 | HTTP \(code) | \(bytes)B | \(ms)ms")
            }
            session.finishTasksAndInvalidate()
        }.resume()
    }

    func refreshRemoteLogs() {
        guard !logEndpoint.isEmpty else {
            store.appendLine("主App", "REMOTE", "未配置日志上报地址")
            return
        }
        store.fetchRemoteLog { [weak self] text in
            guard let self = self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.store.appendLine("主App", "REMOTE", "远端暂无返回内容")
            } else {
                self.store.appendLine("主App", "REMOTE", "远端日志:\n\(trimmed)")
            }
        }
    }

    // MARK: - 日志

    func clearLog() { store.clearLog() }
    func fullLogText() -> String { store.fullLogText() }
    func recentLines(tags: [String]? = nil, sources: [String]? = nil, limit: Int = 20) -> [String] {
        store.recentLines(tags: tags, sources: sources, limit: limit)
    }
    func timeString(_ date: Date) -> String { store.timeString(date) }
}
