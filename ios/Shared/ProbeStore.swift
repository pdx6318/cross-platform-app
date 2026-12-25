import Foundation
import Security

/// 主 App 与隧道扩展共享的配置与日志存储
/// 不依赖 App Group：优先用系统下发的 providerConfiguration 传配置，
/// 日志用 Keychain（同一 App 套件默认共享）+ 可选 HTTP 上报端点，App Group 仅作可选增强
struct ProbeConfig: Codable {
    var targetURL: String = "https://www.baidu.com"
    var interval: Int = 30
    var count: Int = 3
    var startAt: Double? = nil
    var logEndpoint: String = ""
    var attachProbeParams: Bool = true
    var version: Int = 1

    func toProviderConfiguration() -> [String: Any] {
        var d: [String: Any] = [
            "targetURL": targetURL,
            "interval": interval,
            "count": count,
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
        c.logEndpoint = dict["logEndpoint"] as? String ?? ""
        c.attachProbeParams = (dict["attachProbeParams"] as? NSNumber)?.boolValue ?? true
        c.version = (dict["version"] as? NSNumber)?.intValue ?? 1
        c.startAt = (dict["startAt"] as? NSNumber)?.doubleValue
        return c
    }
}

final class ProbeStore {
    static let groupID = "group.com.example.crossapp"
    static let shared = ProbeStore()

    private let lock = NSLock()
    private let service = "com.example.crossapp.probe"
    private let logAccount = "shared.log"
    private let configAccount = "shared.config"
    private let localLogKey = "probe.localLog"
    private let localConfigKey = "probe.localConfig"

    private let groupDefaults = UserDefaults(suiteName: ProbeStore.groupID)
    private let ud = UserDefaults.standard

    private var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProbeStore.groupID)
    }

    private var groupLogURL: URL? {
        containerURL?.appendingPathComponent("shared-probe.log")
    }

    var isGroupAvailable: Bool {
        guard let url = containerURL else { return false }
        do {
            let probe = url.appendingPathComponent(".group-write-test")
            try "ok".write(to: probe, atomically: true, encoding: .utf8)
            try FileManager.default.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }

    var isKeychainAvailable: Bool {
        let token = "kc-\(Int(Date().timeIntervalSince1970))-\(getpid())"
        return keychainSet(logAccount, token)
    }

    var logChannelDescription: String {
        let kc = isKeychainAvailable ? "Keychain✓" : "Keychain✗"
        let ag = isGroupAvailable ? "AppGroup✓" : "AppGroup✗"
        return "\(kc) · \(ag)"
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
            groupDefaults?.set(data, forKey: localConfigKey)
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
        if let data = groupDefaults?.data(forKey: localConfigKey),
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
        lock.lock()
        let endpoint = loadConfigNoLock().logEndpoint
        let localText = (ud.string(forKey: localLogKey) ?? "")
        ud.set(appendCapped(localText, line: line), forKey: localLogKey)

        let kcText = keychainGet(logAccount) ?? ""
        _ = keychainSet(logAccount, appendCapped(kcText, line: line))

        if let url = groupLogURL {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(Data("\(line)\n".utf8))
                try? handle.close()
            } else {
                try? "\(line)\n".write(to: url, atomically: true, encoding: .utf8)
            }
        }
        lock.unlock()

        if !endpoint.isEmpty {
            reportToEndpoint(endpoint, line: line, tag: tag, source: source, at: now)
        }
    }

    func fullLogText() -> String {
        lock.lock()
        defer { lock.unlock() }
        var all: [String] = []
        if let s = ud.string(forKey: localLogKey) { all.append(s) }
        if let s = keychainGet(logAccount) { all.append(s) }
        if let url = groupLogURL, let s = try? String(contentsOf: url, encoding: .utf8) { all.append(s) }
        var seen = Set<String>()
        var unique: [String] = []
        for line in all.split(separator: "\n").map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                unique.append(trimmed)
            }
        }
        unique.sort { $0.prefix(8) < $1.prefix(8) }
        return unique.suffix(300).joined(separator: "\n")
    }

    func recentLines(tags: [String]?, limit: Int = 20) -> [String] {
        var lines = fullLogText().split(separator: "\n").map(String.init)
        if let tags = tags {
            lines = lines.filter { line in tags.contains { line.contains("[\($0)]") } }
        }
        return Array(lines.suffix(limit))
    }

    func clearLog() {
        lock.lock()
        defer { lock.unlock() }
        ud.removeObject(forKey: localLogKey)
        _ = keychainSet(logAccount, "")
        if let url = groupLogURL { try? FileManager.default.removeItem(at: url) }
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
        return Array(lines.suffix(300)).joined(separator: "\n")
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
