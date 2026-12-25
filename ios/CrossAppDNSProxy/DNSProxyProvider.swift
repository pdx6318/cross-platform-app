import Foundation
import NetworkExtension
import Network

/// 独立常驻进程：NEDNSProxyProvider 由系统 nesessionmanager 托管，划掉主 App 后仍继续运行
/// 与 VPN 隧道是不同扩展点，不占用系统唯一的 VPN 通道，可与常开 VPN 并存（非 Always-On VPN）
/// 定时访问跑在这里，DNS 查询透明转发到上游，不影响正常上网
final class DNSProxyProvider: NEDNSProxyProvider {
    private let store = ProbeStore.shared
    private let queue = DispatchQueue(label: "com.example.crossapp.dnsproxy", qos: .utility)
    private let connLock = NSLock()
    private var activeConnections: [NWConnection] = []

    private var fireTimer: Timer?
    private var session: URLSession?
    private var upstreamDNS = "223.5.5.5"

    private var completed = 0
    private var success = 0
    private var failed = 0
    private var total = 3
    private var interval = 30
    private var targetURL = "https://www.baidu.com"
    private var seenVersion = -1

    // MARK: - 生命周期

    override func startProxy(options: [String : Any]?, completionHandler: @escaping (Error?) -> Void) {
        if let first = systemDNSSettings?.first?.servers?.first, !first.isEmpty {
            upstreamDNS = first
        }
        store.appendLine("DNS扩展", "BOOT",
                         "DNS 代理进程已启动 | 上游 DNS \(upstreamDNS) | 不占用 VPN 隧道")
        if !store.isGroupAvailable {
            store.appendLine("DNS扩展", "SHARE", "App Group 共享目录不可用（全能签需注入 App Groups 权限）")
        }
        startSchedule()
        completionHandler(nil)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        fireTimer?.invalidate()
        fireTimer = nil
        session?.finishTasksAndInvalidate()
        session = nil
        connLock.lock()
        activeConnections.forEach { $0.cancel() }
        activeConnections.removeAll()
        connLock.unlock()
        store.appendLine("DNS扩展", "LIFE",
                         "DNS 代理停止 | reason=\(reason.rawValue) | 已完成 \(completed)/\(total)")
        completionHandler()
    }

    // MARK: - DNS 透明转发（保证正常上网不受影响）

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        if let udpFlow = flow as? NEAppProxyUDPFlow {
            guard let local = udpFlow.localEndpoint as? NetworkExtension.NWHostEndpoint else { return false }
            udpFlow.open(withLocalEndpoint: local) { [weak self] error in
                if let error = error {
                    self?.store.appendLine("DNS扩展", "ERR", "UDP 本地端点失败 | \(error.localizedDescription)")
                    return
                }
                self?.readUDP(udpFlow)
            }
            return true
        }
        if let tcpFlow = flow as? NEAppProxyTCPFlow {
            guard let local = tcpFlow.localEndpoint as? NetworkExtension.NWHostEndpoint else { return false }
            tcpFlow.open(withLocalEndpoint: local) { [weak self] error in
                if let error = error {
                    self?.store.appendLine("DNS扩展", "ERR", "TCP 本地端点失败 | \(error.localizedDescription)")
                    return
                }
                self?.handleTCP(tcpFlow)
            }
            return true
        }
        return false
    }

    private func readUDP(_ flow: NEAppProxyUDPFlow) {
        flow.readDatagrams { [weak self] datagrams, endpoints, error in
            guard let self = self else { return }
            if let error = error {
                self.store.appendLine("DNS扩展", "ERR", "读取 DNS UDP 失败 | \(error.localizedDescription)")
                return
            }
            guard let datagrams = datagrams, let endpoints = endpoints else { return }
            for (index, packet) in datagrams.enumerated() where index < endpoints.count {
                self.forwardUDP(packet: packet, origin: endpoints[index], to: flow)
            }
            self.readUDP(flow)
        }
    }

    private func forwardUDP(packet: Data, origin: NetworkExtension.NWEndpoint, to flow: NEAppProxyUDPFlow) {
        let conn = NWConnection(to: Network.NWEndpoint.hostPort(host: .init(upstreamDNS), port: 53), using: .udp)
        track(conn)
        conn.start(queue: queue)
        conn.send(content: packet, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.store.appendLine("DNS扩展", "ERR", "DNS 上游发送失败 | \(error.localizedDescription)")
                self.untrack(conn)
                return
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65535) { data, _, _, recvError in
                if let data = data, recvError == nil {
                    flow.writeDatagrams([data], sentBy: [origin]) { _ in }
                }
                self.untrack(conn)
            }
        })
    }

    private func handleTCP(_ flow: NEAppProxyTCPFlow) {
        let conn = NWConnection(to: Network.NWEndpoint.hostPort(host: .init(upstreamDNS), port: 53), using: .tcp)
        track(conn)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.pumpTCPToUpstream(flow: flow, conn: conn)
                self.pumpTCPToFlow(flow: flow, conn: conn)
            case .failed, .cancelled:
                self.untrack(conn)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func pumpTCPToUpstream(flow: NEAppProxyTCPFlow, conn: NWConnection) {
        flow.readData { [weak self] data, error in
            guard let self = self, error == nil, let data = data, !data.isEmpty else {
                conn.cancel()
                return
            }
            conn.send(content: data, completion: .contentProcessed { error in
                if error != nil {
                    conn.cancel()
                } else {
                    self.pumpTCPToUpstream(flow: flow, conn: conn)
                }
            })
        }
    }

    private func pumpTCPToFlow(flow: NEAppProxyTCPFlow, conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65535) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                flow.write(data) { _ in
                    if isComplete || error != nil {
                        conn.cancel()
                    } else {
                        self.pumpTCPToFlow(flow: flow, conn: conn)
                    }
                }
            } else if isComplete || error != nil {
                conn.cancel()
            } else {
                self.pumpTCPToFlow(flow: flow, conn: conn)
            }
        }
    }

    private func track(_ conn: NWConnection) {
        connLock.lock()
        activeConnections.append(conn)
        connLock.unlock()
    }

    private func untrack(_ conn: NWConnection) {
        connLock.lock()
        activeConnections.removeAll { $0 === conn }
        connLock.unlock()
        conn.cancel()
    }

    // MARK: - 定时调度

    private func refreshConfigIfNeeded() {
        let version = store.scheduleVersion
        guard version != seenVersion else { return }
        seenVersion = version
        targetURL = store.targetURLString
        interval = store.intervalSeconds
        total = store.totalCount
        completed = 0
        success = 0
        failed = 0
        fireTimer?.invalidate()
        fireTimer = nil
        session?.finishTasksAndInvalidate()

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        session = URLSession(configuration: config)

        let startText = store.startAt.map { store.timeString($0) } ?? "立即"
        store.appendLine("DNS扩展", "LIFE",
                         "启动定时 | 开始 \(startText) | 每 \(interval) 秒 | 共 \(total) 次 | \(targetURL)")

        if let d = store.startAt, d > Date() {
            fireTimer = Timer.scheduledTimer(withTimeInterval: d.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                self?.fire()
            }
        } else {
            fire()
        }
    }

    private func startSchedule() {
        refreshConfigIfNeeded()
    }

    @objc private func fire() {
        refreshConfigIfNeeded()
        guard completed < total else { return }
        completed += 1
        performRequest(seq: completed)

        fireTimer?.invalidate()
        if completed >= total {
            fireTimer = nil
            store.appendLine("DNS扩展", "LIFE",
                             "全部 \(total) 次已完成 | 成功 \(success) 失败 \(failed) | DNS 代理仍常驻")
        } else {
            fireTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(interval), repeats: false) { [weak self] _ in
                self?.fire()
            }
        }
    }

    private func performRequest(seq: Int) {
        guard let url = URL(string: targetURL) else {
            store.appendLine("DNS扩展", "ERR", "网址无效 | \(targetURL)")
            return
        }
        let started = Date()
        store.appendLine("DNS扩展", "DNS", "第 \(seq)/\(total) 次开始 | GET \(url.absoluteString)")

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        session?.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            if let error = error {
                self.failed += 1
                self.store.appendLine("DNS扩展", "ERR",
                                      "第 \(seq)/\(self.total) 次失败 | \(error.localizedDescription) | \(ms)ms")
            } else {
                self.success += 1
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                let bytes = data?.count ?? 0
                self.store.appendLine("DNS扩展", "DNS",
                                      "第 \(seq)/\(self.total) 次完成 | HTTP \(code) | \(bytes)B | \(ms)ms")
            }
        }.resume()
    }
}
