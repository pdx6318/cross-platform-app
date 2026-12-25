import Foundation
import Security

/// 主 App 与隧道扩展共享的配置与日志存储
/// 首选 App Group（与全能签证书中 group.c24165f29e30909e.1~5 对齐，也就是圈×这类正规 App 用的同一套机制）：
/// 扩展进程独立常驻，直接写共享目录日志文件；主 App 被划掉后只影响读取，不影响写入。
/// 兜底：providerConfiguration 下发配置 + Keychain + 本地 UserDefaults + 可选 HTTP 上报端点。
struct ProbeConfig: Codable {
    var targetURL: String = "https://www.baidu.com"
    var interval: Int = 30
    var count: Int = 3
    /// true = 立即开始；false = 按 startAt 定时开始（持久化，重开 App 不丢失）
    var startNow: Bool = true
    var startAt: Double? = nil
    var logEndpoint: String = ""
    var attachProbeParams: Bool = true
    var version: Int = 1

    func toProviderConfiguration() -> [String: Any] {
        var d: [String: Any] = [
            "targetURL": targetURL,
            "interval": interval,
            "count": count,
            "startNow": startNow,
            "logEndpoint": logEndpoint,
            "attachProbeParams": attachProbeParams,
            "version": version
        ]
        if let s = startAt { d["startAt"] = s }
        return d
    }

    static func fromProviderConfiguration(_ dict: [String: Any]?) -> ProbeConfig? {
        guard let dict = dict, let url = dict["targetURL"] as? String, !url.isEmpty else { return nil }
        var c = ProbeConfig()
        c.targetURL = url
        c.interval = (dict["interval"] as? NSNumber)?.intValue ?? 30
        c.count = (dict["count"] as? NSNumber)?.intValue ?? 3
        c.startNow = (dict["startNow"] as? NSNumber)?.boolValue ?? (dict["startAt"] == nil)
        c.logEndpoint = dict["logEndpoint"] as? String ?? ""
        c.attachProbeParams = (dict["attachProbeParams"] as? NSNumber)?.boolValue ?? true
        c.version = (dict["version"] as? NSNumber)?.intValue ?? 1
        c.startAt = (dict["startAt"] as? NSNumber)?.doubleValue
        return c
    }
}

final class ProbeStore {
    /// 与全能签证书信息中的「应用程序组」完全一致
    static let groupIDs = [
        "group.c24165f29e30909e.1",
        "group.c24165f29e30909e.2",
        "group.c24165f29e30909e.3",
        "group.c24165f29e30909e.4",
        "group.c24165f29e30909e.5"
    ]

    static let shared = ProbeStore()

    private let lock = NSLock()
    private let service = "com.example.crossapp.probe"
    private let logAccount = "shared.log"
    private let configAccount = "shared.config"
    private let localLogKey = "probe.localLog"
    private let localConfigKey = "probe.localConfig"
    private let logFileName = "shared-probe.log"

    private let ud = UserDefaults.standard
    private var cachedGroupID: String?

    /// 逐个探测证书给出的 App Group，取第一个实际可写的容器
    private func activeContainerURL() -> (id: String, url: URL)? {
        if let id = cachedGroupID, let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
            return (id, url)
        }
        let fm = FileManager.default
        for id in ProbeStore.groupIDs {
            guard let url = fm.containerURL(forSecurityApplicationGroupIdentifier: id) else { continue }
            let probe = url.appendingPathComponent(".group-write-test")
            do {
                try "ok".write(to: probe, atomically: true, encoding: .utf8)
                try fm.removeItem(at: probe)
                cachedGroupID = id
                return (id, url)
            } catch {
                continue
            }
        }
        return nil
    }

    private func allGroupLogURLs() -> [URL] {
        let fm = FileManager.default
        return ProbeStore.groupIDs.compactMap { id in
            fm.containerURL(forSecurityApplicationGroupIdentifier: id)?
                .appendingPathComponent(logFileName)
        }
    }

    var activeGroupID: String? {
        activeContainerURL()?.id
    }

    var isGroupAvailable: Bool {
        activeContainerURL() != nil
    }

    var isKeychainAvailable: Bool {
        let token = "kc-\(Int(Date().timeIntervalSince1970))-\(getpid())"
        return keychainSet(logAccount, token)
    }

    var logChannelDescription: String {
        let kc = isKeychainAvailable ? "Keychain✓" : "Keychain✗"
        let ag: String
        if let id = activeGroupID {
            ag = "AppGroup✓(\(id))"
        } else {
            ag = "AppGroup✗"
        }
        return "\(kc) · \(ag)"
    }

    /// 从 embedded.mobileprovision 读取真实签名 entitlements，定位全能签是否注入 App Group / 网络扩展权限
    func signingDiagnostics() -> String {
        let bid = Bundle.main.bundleIdentifier ?? "?"
        guard let provURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: provURL),
              let text = String(data: data, encoding: .isoLatin1) else {
            return "签名: bundleID=\(bid) | embedded.mobileprovision 不可读"
        }
        func arrayStrings(forKey key: String) -> [String] {
            guard let range = text.range(of: "<key>\(key)</key>") else { return [] }
            let tail = String(text[range.upperBound...])
            guard let a = tail.range(of: "<array>"), let b = tail.range(of: "</array>") else { return [] }
            return String(tail[a.upperBound..<b.lowerBound])
                .components(separatedBy: "<string>").dropFirst()
                .compactMap { $0.components(separatedBy: "</string>").first }
        }
        func stringValue(forKey key: String) -> String? {
            guard let range = text.range(of: "<key>\(key)</key>") else { return nil }
            let tail = String(text[range.upperBound...])
            guard tail.hasPrefix("<string>") else { return nil }
            return tail.dropFirst("<string>".count).components(separatedBy: "</string>").first
        }
        let groups = arrayStrings(forKey: "com.apple.security.application-groups")
        let ne = arrayStrings(forKey: "com.apple.developer.networking.networkextension")
        let team = stringValue(forKey: "com.apple.developer.team-identifier") ?? "?"
        return "签名: bundleID=\(bid) team=\(team) NE=[\(ne.joined(separator: ","))] AppGroup=[\(groups.joined(separator: ","))]"
    }

    /// App Group 逐个探测详情，便于确认是「未注入 entitlements」还是「容器不可写」
    func groupProbeDiagnostics() -> String {
        let fm = FileManager.default
        return ProbeStore.groupIDs.map { id in
            guard let url = fm.containerURL(forSecurityApplicationGroupIdentifier: id) else {
                return "\(id):nil"
            }
            let probe = url.appendingPathComponent(".group-diag-\(getpid())")
            do {
                try "ok".write(to: probe, atomically: true, encoding: .utf8)
                try? fm.removeItem(at: probe)
                return "\(id):可写"
            } catch {
                return "\(id):不可写(\(error.localizedDescription))"
            }
        }.joined(separator: " | ")
    }

    // MARK: - 配置

    func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("hthttps://") { s = String(s.dropFirst(2)) }
        else if s.hasPrefix("hthttp://") { s = String(s.dropFirst(2)) }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") && !s.isEmpty {
            s = "https://" + s
        }
        return s
    }

    func saveConfig(_ config: ProbeConfig) {
        var c = config
        c.targetURL = normalizeURL(c.targetURL)
        c.logEndpoint = c.logEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        c.interval = max(1, min(86400, c.interval))
        c.count = max(1, min(9999, c.count))

        lock.lock()
        defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(c) {
            ud.set(data, forKey: localConfigKey)
            if let (_, url) = activeContainerURL() {
                try? data.write(to: url.appendingPathComponent("shared-config.json"), options: .atomic)
            }
            _ = keychainSet(configAccount, String(data: data, encoding: .utf8) ?? "")
        }
    }

    func loadConfig() -> ProbeConfig {
        lock.lock()
        defer { lock.unlock() }
        if let s = keychainGet(configAccount), let data = s.data(using: .utf8),
           let c = try? JSONDecoder().decode(ProbeConfig.self, from: data) {
            return c
        }
        if let (_, url) = activeContainerURL(),
           let data = try? Data(contentsOf: url.appendingPathComponent("shared-config.json")),
           let c = try? JSONDecoder().decode(ProbeConfig.self, from: data) {
            return c
        }
        if let data = ud.data(forKey: localConfigKey),
           let c = try? JSONDecoder().decode(ProbeConfig.self, from: data) {
            return c
        }
        return ProbeConfig()
    }

    func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    // MARK: - 日志

    /// source: "主App" / "Tunnel"；tag: BOOT / LIFE / TUNNEL / MANUAL / ERR / SHARE / REMOTE
    func appendLine(_ source: String, _ tag: String, _ message: String) {
        let now = Date()
        let line = "\(timeString(now)) | \(source) | PID \(getpid()) | [\(tag)] | \(message)"
        let lineData = Data("\(line)\n".utf8)

        lock.lock()
        let endpoint = loadConfigNoLock().logEndpoint

        // 1) App Group 共享日志文件：与圈×的日志机制一致，扩展进程直接追加写，主 App 划掉不影响
        if let (_, url) = activeContainerURL() {
            let logURL = url.appendingPathComponent(logFileName)
            appendData(lineData, to: logURL)
        }

        // 2) Keychain 兜底（同 App 套件默认共享）
        let kcText = keychainGet(logAccount) ?? ""
        _ = keychainSet(logAccount, appendCapped(kcText, line: line))

        // 3) 主 App 本地 UserDefaults 兜底
        let localText = ud.string(forKey: localLogKey) ?? ""
        ud.set(appendCapped(localText, line: line), forKey: localLogKey)
        lock.unlock()

        // 4) 可选 HTTP 上报端点
        if !endpoint.isEmpty {
            reportToEndpoint(endpoint, line: line, tag: tag, source: source, at: now)
        }
    }

    /// 按 Apple《共享数据》规范用 NSFileCoordinator 协调主 App 与扩展两个进程对共享日志的并发写入；
    /// 协调失败时退化为直接追加写，保证日志不丢。绝不使用 atomically 覆盖旧日志。
    private func appendData(_ data: Data, to url: URL) {
        let fm = FileManager.default
        func writeAppend(_ target: URL) {
            if !fm.fileExists(atPath: target.path) {
                try? data.write(to: target, options: .atomic)
                return
            }
            if let handle = try? FileHandle(forWritingTo: target) {
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                handle.write(data)
            } else if let old = try? Data(contentsOf: target) {
                try? (old + data).write(to: target, options: .atomic)
            }
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordError: NSError?
        coordinator.coordinate(writingItemAt: url, options: [.forMerging], error: &coordError) { absURL in
            writeAppend(absURL)
        }
        if coordError != nil { writeAppend(url) }
    }

    func fullLogText() -> String {
        lock.lock()
        defer { lock.unlock() }
        var all: [String] = []
        for url in allGroupLogURLs() {
            if let s = try? String(contentsOf: url, encoding: .utf8) { all.append(s) }
        }
        if let s = keychainGet(logAccount) { all.append(s) }
        if let s = ud.string(forKey: localLogKey) { all.append(s) }
        var seen = Set<String>()
        var unique: [String] = []
        for line in all.split(separator: "\n").map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                unique.append(trimmed)
            }
        }
        unique.sort { $0.prefix(8) < $1.prefix(8) }
        return unique.suffix(400).joined(separator: "\n")
    }

    func recentLines(tags: [String]? = nil, sources: [String]? = nil, limit: Int = 20) -> [String] {
        var lines = fullLogText().split(separator: "\n").map(String.init)
        if let tags = tags {
            lines = lines.filter { line in tags.contains { line.contains("[\($0)]") } }
        }
        if let sources = sources {
            lines = lines.filter { line in sources.contains { line.contains("| \($0) | PID ") } }
        }
        return Array(lines.suffix(limit))
    }

    func clearLog() {
        lock.lock()
        defer { lock.unlock() }
        ud.removeObject(forKey: localLogKey)
        _ = keychainSet(logAccount, "")
        for url in allGroupLogURLs() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 从日志上报端点拉取远端日志文本（需端点支持 GET 返回文本）
    func fetchRemoteLog(completion: @escaping (String) -> Void) {
        let endpoint = loadConfig().logEndpoint
        guard !endpoint.isEmpty, let url = URL(string: endpoint) else {
            completion("")
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        req.httpMethod = "GET"
        URLSession.shared.dataTask(with: req) { data, _, error in
            guard error == nil, let data = data else { completion(""); return }
            let text = String(data: data, encoding: .utf8) ?? ""
            completion(text)
        }.resume()
    }

    /// 访问网址时附加探针参数，便于在目标站服务器访问日志中直接核对
    func urlWithProbeParams(_ raw: String, seq: Int) -> String {
        let cfg = loadConfig()
        guard cfg.attachProbeParams, let url = URL(string: raw) else { return raw }
        let ts = Int(Date().timeIntervalSince1970)
        let param = "__crossapp_probe=\(ts)&__crossapp_seq=\(seq)"
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var items = comps?.queryItems ?? []
        items.append(URLQueryItem(name: "__crossapp_probe", value: "\(ts)"))
        items.append(URLQueryItem(name: "__crossapp_seq", value: "\(seq)"))
        comps?.queryItems = items
        return comps?.url?.absoluteString ?? raw + (raw.contains("?") ? "&" : "?") + param
    }

    // MARK: - 内部工具

    private func appendCapped(_ text: String, line: String) -> String {
        let lines = (text + "\n" + line).split(separator: "\n").map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return Array(lines.suffix(400)).joined(separator: "\n")
    }

    private func loadConfigNoLock() -> ProbeConfig {
        if let s = keychainGet(configAccount), let data = s.data(using: .utf8),
           let c = try? JSONDecoder().decode(ProbeConfig.self, from: data) { return c }
        return ProbeConfig()
    }

    private func reportToEndpoint(_ endpoint: String, line: String, tag: String, source: String, at: Date) {
        guard let url = URL(string: endpoint) else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "line": line,
            "tag": tag,
            "source": source,
            "pid": getpid(),
            "ts": Int(at.timeIntervalSince1970)
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [])
        URLSession.shared.dataTask(with: req).resume()
    }

    private func keychainGet(_ account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private func keychainSet(_ account: String, _ value: String) -> Bool {
        let data = Data(value.utf8)
        let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility
        ]
        let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = accessibility
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return false
    }
}
