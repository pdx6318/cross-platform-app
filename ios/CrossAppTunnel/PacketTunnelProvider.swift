import Foundation
import NetworkExtension

/// 独立常驻进程：由系统 neagent 托管，划掉主 App 后仍按配置定时访问目标网址
/// 配置由主 App 通过 NETunnelProviderProtocol.providerConfiguration 下发，不依赖 App Group
/// 隧道不接管公网流量，仅用于让本扩展进程保持存活
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let store = ProbeStore.shared
    /// 扩展进程没有 UIApplication，DispatchQueue.main / Timer 依赖主 RunLoop 可能永不触发；
    /// 使用独立 GCD 串行队列 + asyncAfter，完全不依赖 RunLoop
    private let scheduleQueue = DispatchQueue(label: "com.example.crossapp.schedule", qos: .utility)
    private var pendingWork: DispatchWorkItem?
    private var session: URLSession?

    private var completed = 0
    private var success = 0
    private var failed = 0
    private var total = 3
    private var interval = 30
    private var targetURL = "https://www.baidu.com"
    private var config = ProbeConfig()

    override func startTunnel(options: [String : NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        // 入口即写共享日志：即使后续隧道建立失败，也能确认扩展进程被系统拉起
        store.appendLine("Tunnel", "BOOT", "startTunnel 入口 | PID \(getpid()) | AppGroup \(store.isGroupAvailable ? "可写" : "不可用")")

        // 只覆盖隧道自身网段，不接管公网流量、不设 DNS
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["10.8.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: "10.8.0.0", subnetMask: "255.255.255.252")]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else {
                completionHandler(error)
                return
            }
            if let error = error {
                self.store.appendLine("Tunnel", "ERR", "隧道建立失败 | \(error.localizedDescription)")
                completionHandler(error)
                return
            }
            // 优先使用系统随隧道配置下发的参数，避免依赖 App Group
            let proto = self.protocolConfiguration as? NETunnelProviderProtocol
            let fromProvider = ProbeConfig.fromProviderConfiguration(proto?.providerConfiguration)
            self.config = fromProvider ?? self.store.loadConfig()
            let source = fromProvider != nil ? "providerConfiguration" : "Keychain/本地"
            self.store.appendLine("Tunnel", "BOOT",
                                  "隧道已启动 | 不接管公网流量 | 配置来源 \(source) | 日志通道 \(self.store.logChannelDescription)")
            self.store.appendLine("Tunnel", "LIFE",
                                  "扩展独立进程 PID \(getpid()) | 上划关闭主 App 后本进程继续定时访问并追加写共享日志")
            self.startSchedule(self.config)
            self.pumpPackets()
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        pendingWork?.cancel()
        pendingWork = nil
        session?.finishTasksAndInvalidate()
        session = nil
        store.appendLine("Tunnel", "LIFE", "隧道停止 | reason=\(reason.rawValue) | 已完成 \(completed)/\(total)")
        completionHandler()
    }

    // MARK: - 定时调度

    private func startSchedule(_ cfg: ProbeConfig) {
        targetURL = cfg.targetURL
        interval = cfg.interval
        total = cfg.count
        completed = 0
        success = 0
        failed = 0

        let cfgSession = URLSessionConfiguration.ephemeral
        cfgSession.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfgSession.urlCache = nil
        cfgSession.timeoutIntervalForRequest = 10
        session = URLSession(configuration: cfgSession)

        let wait = cfg.startAt.map { max(0, $0 - Date().timeIntervalSince1970) } ?? 0
        let startText: String
        if let s = cfg.startAt {
            let d = Date(timeIntervalSince1970: s)
            let days = Calendar.current.dateComponents([.day], from: Date(), to: d).day ?? 0
            let dayTag = days <= 0 ? "今天" : (days == 1 ? "明天" : "\(days)天后")
            startText = "\(store.timeString(d))（\(dayTag)）"
        } else {
            startText = "立即"
        }
        store.appendLine("Tunnel", "LIFE",
                         "启动定时 | 开始 \(startText) | 首次等待 \(Int(wait)) 秒 | 每 \(interval) 秒 | 共 \(total) 次 | GCD 调度 | \(targetURL)")
        scheduleNext(delay: wait)
    }

    private func scheduleNext(delay: TimeInterval) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.fire()
        }
        pendingWork = work
        scheduleQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @objc private func fire() {
        guard completed < total else { return }
        completed += 1
        performRequest(seq: completed)

        if completed >= total {
            pendingWork = nil
            store.appendLine("Tunnel", "LIFE",
                             "全部 \(total) 次已完成 | 成功 \(success) 失败 \(failed) | 隧道仍保持常驻")
        } else {
            scheduleNext(delay: TimeInterval(interval))
        }
    }

    private func performRequest(seq: Int) {
        let actualURL = store.urlWithProbeParams(targetURL, seq: seq)
        guard let url = URL(string: actualURL) else {
            store.appendLine("Tunnel", "ERR", "网址无效 | \(targetURL)")
            return
        }
        let started = Date()
        store.appendLine("Tunnel", "TUNNEL", "第 \(seq)/\(total) 次开始 | GET \(actualURL)")

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        session?.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error = error {
                self.failed += 1
                self.store.appendLine("Tunnel", "ERR",
                                      "第 \(seq)/\(self.total) 次失败 | \(error.localizedDescription) | \(ms)ms")
            } else {
                self.success += 1
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bytes = data?.count ?? 0
                self.store.appendLine("Tunnel", "TUNNEL",
                                      "第 \(seq)/\(self.total) 次完成 | HTTP \(code) | \(bytes)B | \(ms)ms")
            }
        }.resume()
    }

    /// 隧道不接管路由，正常情况下无数据包；保留读取循环避免系统认为隧道失活
    private func pumpPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self = self else { return }
            if !packets.isEmpty {
                self.packetFlow.writePackets(packets, withProtocols: protocols)
            }
            self.pumpPackets()
        }
    }
}
