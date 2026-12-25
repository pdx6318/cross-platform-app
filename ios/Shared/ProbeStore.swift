import Foundation

/// 主 App 与 DNS 代理扩展共享的配置与日志存储（App Group 容器）
/// 划掉主 App 后扩展仍可读写这里的文件，重开主 App 即可看到完整时间线
final class ProbeStore {
    static let groupID = "group.com.example.crossapp"
    static let shared = ProbeStore()

    private let defaults = UserDefaults(suiteName: ProbeStore.groupID) ?? .standard
    private let lock = NSLock()

    /// App Group 共享容器是否真正可用（全能签重签时必须注入 App Groups 权限）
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

    private var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProbeStore.groupID)
    }

    private var logURL: URL? {
        containerURL?.appendingPathComponent("shared-probe.log")
    }

    private let urlKey = "probe.targetURL"
    private let intervalKey = "probe.interval"
    private let countKey = "probe.count"
    private let startAtKey = "probe.startAt"
    private let lastLogAtKey = "probe.lastLogAt"
    private let versionKey = "probe.scheduleVersion"

    func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("hthttps://") { s = String(s.dropFirst(2)) }
        else if s.hasPrefix("hthttp://") { s = String(s.dropFirst(2)) }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") && !s.isEmpty {
            s = "https://" + s
        }
        return s
    }

    var targetURLString: String {
        get {
            let s = defaults.string(forKey: urlKey) ?? ""
            return s.isEmpty ? "https://www.baidu.com" : normalizeURL(s)
        }
        set { defaults.set(normalizeURL(newValue), forKey: urlKey) }
    }

    var intervalSeconds: Int {
        get {
            let v = defaults.integer(forKey: intervalKey)
            return v > 0 ? v : 30
        }
        set { defaults.set(max(1, min(86400, newValue)), forKey: intervalKey) }
    }

    var totalCount: Int {
        get {
            let v = defaults.integer(forKey: countKey)
            return v > 0 ? v : 3
        }
        set { defaults.set(max(1, min(9999, newValue)), forKey: countKey) }
    }

    var startAt: Date? {
        get {
            guard let v = defaults.object(forKey: startAtKey) as? Double else { return nil }
            return Date(timeIntervalSince1970: v)
        }
        set {
            if let d = newValue {
                defaults.set(d.timeIntervalSince1970, forKey: startAtKey)
            } else {
                defaults.removeObject(forKey: startAtKey)
            }
        }
    }

    /// 每次主 App 点「保存并启用」递增，扩展据此重置计数并重新调度
    var scheduleVersion: Int {
        get { defaults.integer(forKey: versionKey) }
        set { defaults.set(newValue, forKey: versionKey) }
    }

    func lastLogTimestamp() -> Double? {
        defaults.object(forKey: lastLogAtKey) as? Double
    }

    func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    /// source: "主App" 或 "DNS扩展"；tag: BOOT / LIFE / DNS / MANUAL / ERR / SHARE
    func appendLine(_ source: String, _ tag: String, _ message: String) {
        let now = Date()
        let line = "\(timeString(now)) | \(source) | PID \(getpid()) | [\(tag)] | \(message)"
        lock.lock()
        defer { lock.unlock() }
        guard let url = logURL else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data("\(line)\n".utf8))
            try? handle.close()
        } else {
            try? "\(line)\n".write(to: url, atomically: true, encoding: .utf8)
        }
        defaults.set(now.timeIntervalSince1970, forKey: lastLogAtKey)
    }

    func fullLogText() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let url = logURL else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func clearLog() {
        lock.lock()
        defer { lock.unlock() }
        if let url = logURL { try? FileManager.default.removeItem(at: url) }
        defaults.removeObject(forKey: lastLogAtKey)
    }

    func recentLines(tags: [String]?, limit: Int = 20) -> [String] {
        var lines = fullLogText().split(separator: "\n").map(String.init)
        if let tags = tags {
            lines = lines.filter { line in tags.contains { line.contains("[\($0)]") } }
        }
        return Array(lines.suffix(limit))
    }
}
