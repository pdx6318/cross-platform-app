import Foundation
import UIKit
import NetworkExtension

/// 主 App：负责配置、启停 VPN 隧道扩展、查看共享日志
/// 真正的定时任务运行在 CrossAppTunnel.appex 独立进程中，划掉主 App 不受影响
final class BackgroundProbe: NSObject {
    static let shared = BackgroundProbe()

    private let store = ProbeStore.shared
    private let tunnelBundleID = "com.example.crossapp.tunnel"
    private var manager: NETunnelProviderManager?

    private(set) var vpnStatus: NEVPNStatus = .invalid
    private(set) var tunnelError: String = ""
    private(set) var launchCount: Int = 0
    private(set) var lastGapDescription: String = "—"
    let pid = getpid()

    // MARK: - 配置（写入 App Group，供扩展读取）

    var targetURLString: String {
        get { store.targetURLString }
        set { store.targetURLString = newValue }
    }
    var intervalSeconds: Int {
        get { store.intervalSeconds }
        set { store.intervalSeconds = newValue }
    }
    var totalCount: Int {
        get { store.totalCount }
        set { store.totalCount = newValue }
    }
    var startAt: Date? {
        get { store.startAt }
        set { store.startAt = newValue }
    }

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

        var gapText = "首次安装"
        if let lastLog = store.lastLogTimestamp() {
            let gap = Int(Date().timeIntervalSince(Date(timeIntervalSince1970: lastLog)))
            if gap > 20 {
                gapText = "距上次日志 \(gap) 秒（主 App 曾关闭或后台无活动）"
            } else {
                gapText = "距上次日志 \(gap) 秒（日志连续）"
            }
        }
        lastGapDescription = gapText
        store.appendLine("主App", "BOOT", "主 App 启动 #\(launchCount) | \(gapText)")
    }

    // MARK: - 隧道管理

    private func reloadTunnelManager() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self = self else { return }
            if let error = error {
                self.store.appendLine("主App", "ERR", "读取 VPN 配置失败 | \(error.localizedDescription)")
                return
            }
            self.manager = managers?.first(where: { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == self.tunnelBundleID })
                ?? managers?.first
                ?? NETunnelProviderManager()
            self.vpnStatus = self.manager?.connection.status ?? .invalid
            self.store.appendLine("主App", "LIFE", "当前后台常驻状态: \(self.statusText(self.vpnStatus))")
        }
    }

    /// 保存定时配置并启动/重启常驻扩展
    func applyAndStart(url: String, interval: Int, count: Int, startAt date: Date?) {
        targetURLString = url
        intervalSeconds = interval
        totalCount = count
        startAt = date
        let startText = date.map { store.timeString($0) } ?? "立即"
        store.appendLine("主App", "LIFE",
                         "保存配置 | 开始 \(startText) | 每 \(intervalSeconds) 秒 | 共 \(totalCount) 次 | \(targetURLString)")
        startTunnel()
    }

    func startTunnel() {
        let mgr = manager ?? NETunnelProviderManager()
        manager = mgr
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = tunnelBundleID
        proto.serverAddress = "127.0.0.1"
        mgr.protocolConfiguration = proto
        mgr.localizedDescription = "CrossApp 后台定时"
        mgr.isEnabled = true

        store.appendLine("主App", "LIFE", "正在启用后台常驻（隧道扩展 \(tunnelBundleID)）")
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

    @objc private func vpnStatusChanged() {
        let newStatus = manager?.connection.status ?? .invalid
        let oldStatus = vpnStatus
        vpnStatus = newStatus
        if newStatus != oldStatus {
            store.appendLine("主App", "LIFE", "后台常驻状态: \(statusText(newStatus))")
            if newStatus == .connected { tunnelError = "" }
        }
    }

    func statusText(_ status: NEVPNStatus) -> String {
        switch status {
        case .invalid: return "未配置"
        case .disconnected: return "已关闭"
        case .connecting: return "连接中"
        case .connected: return "运行中（扩展独立常驻）"
        case .reasserting: return "重连中"
        case .disconnecting: return "关闭中"
        @unknown default: return "未知"
        }
    }

    // MARK: - 手动访问（主 App 侧，用于验证网址可达）

    func runOnceManually() {
        guard let url = URL(string: targetURLString) else {
            store.appendLine("主App", "ERR", "网址无效 | \(targetURLString)")
            return
        }
        let started = Date()
        store.appendLine("主App", "MANUAL", "手动开始 | GET \(url.absoluteString)")
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config)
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

    // MARK: - 日志

    func clearLog() { store.clearLog() }
    func fullLogText() -> String { store.fullLogText() }
    func recentLines(tags: [String]?, limit: Int = 20) -> [String] { store.recentLines(tags: tags, limit: limit) }
    func timeString(_ date: Date) -> String { store.timeString(date) }
}
