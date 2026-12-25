import Foundation
import UIKit
import NetworkExtension

/// 主 App：负责配置、启停 DNS 代理扩展、查看共享日志
/// 真正的定时任务运行在 CrossAppDNSProxy.appex 独立进程中，划掉主 App 不受影响
/// DNS 代理与 VPN 隧道是不同扩展点，不占用系统唯一的 VPN 通道
final class BackgroundProbe: NSObject {
    static let shared = BackgroundProbe()

    private let store = ProbeStore.shared
    private let dnsProxyBundleID = "com.example.crossapp.dnsproxy"
    private let manager = NEDNSProxyManager.shared()

    private(set) var proxyEnabled: Bool = false
    private(set) var proxyError: String = ""
    private(set) var launchCount: Int = 0
    private(set) var lastGapDescription: String = "—"
    let pid = getpid()

    var groupAvailable: Bool { store.isGroupAvailable }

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
        NotificationCenter.default.addObserver(self, selector: #selector(configChanged),
                                               name: .NEVPNConfigurationChange, object: nil)
        reloadProxyState()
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
        store.appendLine("主App", "SHARE",
                         store.isGroupAvailable ? "App Group 共享目录正常" : "App Group 共享目录不可用（全能签需勾选 App Groups 权限）")
    }

    // MARK: - DNS 代理管理

    private func reloadProxyState() {
        manager.loadFromPreferences { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.proxyError = "读取 DNS 代理配置失败 | \(error.localizedDescription)"
                self.store.appendLine("主App", "ERR", self.proxyError)
                return
            }
            self.proxyEnabled = self.manager.isEnabled
            self.store.appendLine("主App", "LIFE", "当前 DNS 代理状态: \(self.statusText())")
        }
    }

    /// 保存定时配置并启动/重启常驻 DNS 代理扩展
    func applyAndStart(url: String, interval: Int, count: Int, startAt date: Date?) {
        targetURLString = url
        intervalSeconds = interval
        totalCount = count
        startAt = date
        store.scheduleVersion += 1
        let startText = date.map { store.timeString($0) } ?? "立即"
        store.appendLine("主App", "LIFE",
                         "保存配置 | 开始 \(startText) | 每 \(intervalSeconds) 秒 | 共 \(totalCount) 次 | \(targetURLString)")
        enableProxy()
    }

    func enableProxy() {
        manager.loadFromPreferences { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.proxyError = "加载 DNS 代理配置失败 | \(error.localizedDescription)"
                self.store.appendLine("主App", "ERR", self.proxyError)
                return
            }
            let proto = NEDNSProxyProviderProtocol()
            proto.providerBundleIdentifier = self.dnsProxyBundleID
            self.manager.providerProtocol = proto
            self.manager.localizedDescription = "CrossApp 后台定时"
            self.manager.isEnabled = true

            self.store.appendLine("主App", "LIFE", "正在启用 DNS 代理扩展 \(self.dnsProxyBundleID)")
            self.manager.saveToPreferences { [weak self] saveError in
                guard let self = self else { return }
                if let saveError = saveError {
                    let msg = "启用 DNS 代理失败 | \(saveError.localizedDescription) | 证书可能不含 dns-proxy 权限"
                    self.proxyError = msg
                    self.store.appendLine("主App", "ERR", msg)
                    return
                }
                self.proxyEnabled = true
                self.proxyError = ""
                self.store.appendLine("主App", "LIFE", "DNS 代理已启用，等待扩展进程写入 [DNS] 日志")
            }
        }
    }

    func stopProxy() {
        manager.loadFromPreferences { [weak self] _ in
            guard let self = self else { return }
            self.manager.isEnabled = false
            self.manager.saveToPreferences { [weak self] error in
                guard let self = self else { return }
                if let error = error {
                    self.proxyError = "停用 DNS 代理失败 | \(error.localizedDescription)"
                    self.store.appendLine("主App", "ERR", self.proxyError)
                    return
                }
                self.proxyEnabled = false
                self.store.appendLine("主App", "LIFE", "已停止 DNS 代理")
            }
        }
    }

    @objc private func configChanged() {
        manager.loadFromPreferences { [weak self] _ in
            guard let self = self else { return }
            let enabled = self.manager.isEnabled
            if enabled != self.proxyEnabled {
                self.proxyEnabled = enabled
                self.store.appendLine("主App", "LIFE", "DNS 代理状态变化: \(self.statusText())")
            }
        }
    }

    func statusText() -> String {
        proxyEnabled ? "运行中（DNS 代理独立常驻）" : "未启用"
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
