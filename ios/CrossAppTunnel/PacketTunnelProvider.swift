import Foundation
import NetworkExtension

/// 独立常驻进程：由系统 neagent 托管，划掉主 App 后仍按共享配置定时访问目标网址
/// 隧道不接管公网流量，仅用于让本扩展进程保持存活
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let store = ProbeStore.shared
    private var fireTimer: Timer?
    private var session: URLSession?

    private var completed = 0
    private var success = 0
    private var failed = 0
    private var total = 3
    private var interval = 30
    private var targetURL = "https://www.baidu.com"

    override func startTunnel(options: [String : NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        // 不配置任何路由与 DNS，不接管、不修改正常上网流量
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["10.8.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = []
        settings.ipv4Settings = ipv4
        settings.mtu = 1500

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else {
                completionHandler(error)
                return
            }
            if let error = error {
                self.store.appendLine("扩展", "ERR", "隧道建立失败 | \(error.localizedDescription)")
                completionHandler(error)
                return
            }
            self.store.appendLine("扩展", "BOOT", "隧道已启动 | 不接管公网流量 | 进程独立常驻")
            self.startSchedule()
            self.pumpPackets()
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        fireTimer?.invalidate()
        fireTimer = nil
        session?.finishTasksAndInvalidate()
        session = nil
        store.appendLine("扩展", "LIFE", "隧道停止 | reason=\(reason.rawValue) | 已完成 \(completed)/\(total)")
        completionHandler()
    }

    // MARK: - 定时调度

    private func startSchedule() {
        targetURL = store.targetURLString
        interval = store.intervalSeconds
        total = store.totalCount
        completed = 0
        success = 0
        failed = 0
        fireTimer?.invalidate()

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        session = URLSession(configuration: config)

        let startText = store.startAt.map { store.timeString($0) } ?? "立即"
        store.appendLine("扩展", "LIFE",
                         "启动定时 | 开始 \(startText) | 每 \(interval) 秒 | 共 \(total) 次 | \(targetURL)")

        if let d = store.startAt, d > Date() {
            fireTimer = Timer.scheduledTimer(withTimeInterval: d.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                self?.fire()
            }
        } else {
            fire()
        }
    }

    @objc private func fire() {
        guard completed < total else { return }
        completed += 1
        performRequest(seq: completed)

        fireTimer?.invalidate()
        if completed >= total {
            fireTimer = nil
            store.appendLine("扩展", "LIFE",
                             "全部 \(total) 次已完成 | 成功 \(success) 失败 \(failed) | 隧道仍保持常驻")
        } else {
            fireTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(interval), repeats: false) { [weak self] _ in
                self?.fire()
            }
        }
    }

    private func performRequest(seq: Int) {
        guard let url = URL(string: targetURL) else {
            store.appendLine("扩展", "ERR", "网址无效 | \(targetURL)")
            return
        }
        let started = Date()
        store.appendLine("扩展", "TUNNEL", "第 \(seq)/\(total) 次开始 | GET \(url.absoluteString)")

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        session?.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error = error {
                self.failed += 1
                self.store.appendLine("扩展", "ERR",
                                      "第 \(seq)/\(self.total) 次失败 | \(error.localizedDescription) | \(ms)ms")
            } else {
                self.success += 1
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bytes = data?.count ?? 0
                self.store.appendLine("扩展", "TUNNEL",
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
