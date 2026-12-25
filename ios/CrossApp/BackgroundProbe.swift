import Foundation
import UIKit

/// 轻量自定时访问探测器
/// 仅保留：设定开始时间 + 访问频率 + 访问次数 + 访问网页 + 清晰日志
/// 不含定位、静音音频、心跳、通知、后台续期
final class BackgroundProbe: NSObject {
    static let shared = BackgroundProbe()

    private enum Tag: String {
        case boot = "BOOT"
        case life = "LIFE"
        case run = "RUN"
        case manual = "MANUAL"
        case error = "ERR"
    }

    enum RunState: String {
        case idle = "未启动"
        case waiting = "等待开始时间"
        case running = "执行中"
        case done = "已完成"
    }

    private let logLock = NSLock()
    private var fireTimer: Timer?

    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var logURL: URL { docs.appendingPathComponent("probe.log") }
    private var launchURL: URL { docs.appendingPathComponent("launch.log") }

    private let urlKey = "probe.targetURL"
    private let intervalKey = "probe.interval"
    private let countKey = "probe.count"
    private let startAtKey = "probe.startAt"
    private let lastLogAtKey = "probe.lastLogAt"
    private let lastPidKey = "probe.lastPid"

    let pid = getpid()

    // MARK: - 持久化配置

    private func normalizeURL(_ raw: String) -> String {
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
            let s = UserDefaults.standard.string(forKey: urlKey) ?? ""
            return s.isEmpty ? "https://www.baidu.com" : normalizeURL(s)
        }
        set {
            let fixed = normalizeURL(newValue)
            UserDefaults.standard.set(fixed, forKey: urlKey)
            appendLine(.life, "目标网址设为 \(fixed)")
        }
    }

    var intervalSeconds: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: intervalKey)
            return v > 0 ? v : 30
        }
        set {
            let v = max(1, min(86400, newValue))
            UserDefaults.standard.set(v, forKey: intervalKey)
            appendLine(.life, "访问频率设为每 \(v) 秒")
        }
    }

    var totalCount: Int {
        get {
            let v = UserDefaults.standard.integer(forKey: countKey)
            return v > 0 ? v : 3
        }
        set {
            let v = max(1, min(9999, newValue))
            UserDefaults.standard.set(v, forKey: countKey)
            appendLine(.life, "访问次数设为 \(v) 次")
        }
    }

    var startAt: Date? {
        get {
            guard let v = UserDefaults.standard.object(forKey: startAtKey) as? Double else { return nil }
            return Date(timeIntervalSince1970: v)
        }
        set {
            if let d = newValue {
                UserDefaults.standard.set(d.timeIntervalSince1970, forKey: startAtKey)
            } else {
                UserDefaults.standard.removeObject(forKey: startAtKey)
            }
        }
    }

    // MARK: - 运行状态

    private(set) var state: RunState = .idle
    private(set) var completedCount: Int = 0
    private(set) var successCount: Int = 0
    private(set) var failCount: Int = 0
    private(set) var lastRunAt: Date?
    private(set) var nextRunAt: Date?
    private(set) var lastRunResult: String = "尚未执行"
    private(set) var launchCount: Int = 0
    private(set) var isBackgroundActive: Bool = false
    private(set) var lastGapDescription: String = "—"

    override init() {
        super.init()
        isBackgroundActive = UIApplication.shared.applicationState == .background
        loadLaunchInfo()
        NotificationCenter.default.addObserver(self, selector: #selector(enterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enterForeground),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func start() {
        // 无后台保活、无通知、无定位，仅初始化
    }

    @objc private func enterBackground() {
        isBackgroundActive = true
        appendLine(.life, "进入后台 | PID \(pid)")
    }

    @objc private func enterForeground() {
        isBackgroundActive = false
        appendLine(.life, "回到前台 | PID \(pid)")
    }

    // MARK: - 定时任务调度

    /// 启动自定时：startAt 为 nil 或过去时间则立即开始第一次
    func startSchedule(startAt date: Date?, interval: Int, count: Int) {
        intervalSeconds = interval
        totalCount = count
        startAt = date
        fireTimer?.invalidate()
        completedCount = 0
        successCount = 0
        failCount = 0
        lastRunResult = "尚未执行"
        nextRunAt = nil

        let startText = date.map { timeString($0) } ?? "立即"
        appendLine(.life, "启动定时 | 开始 \(startText) | 每 \(intervalSeconds) 秒 | 共 \(totalCount) 次 | \(targetURLString)")

        if let d = date, d > Date() {
            state = .waiting
            nextRunAt = d
            fireTimer = Timer.scheduledTimer(withTimeInterval: d.timeIntervalSinceNow, repeats: false) { [weak self] _ in
                self?.fire()
            }
        } else {
            state = .running
            fire()
        }
    }

    func stopSchedule() {
        fireTimer?.invalidate()
        fireTimer = nil
        if state != .idle {
            appendLine(.life, "已停止 | 完成 \(completedCount)/\(totalCount) 次 | PID \(pid)")
        }
        state = .idle
        nextRunAt = nil
    }

    private func fire() {
        if state == .waiting {
            state = .running
            appendLine(.life, "到达开始时间，开始执行 | PID \(pid)")
        }
        guard state == .running, completedCount < totalCount else { return }
        completedCount += 1
        performRequest(seq: completedCount, manual: false)
        armNext()
    }

    private func armNext() {
        fireTimer?.invalidate()
        fireTimer = nil
        if completedCount >= totalCount {
            state = .done
            nextRunAt = nil
            appendLine(.life, "全部 \(totalCount) 次已完成 | 成功 \(successCount) 失败 \(failCount) | PID \(pid)")
            return
        }
        let next = Date().addingTimeInterval(TimeInterval(intervalSeconds))
        nextRunAt = next
        fireTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalSeconds), repeats: false) { [weak self] _ in
            self?.fire()
        }
    }

    /// 手动访问一次，不计入定时次数
    func runOnceManually() {
        performRequest(seq: completedCount + 1, manual: true)
    }

    private func performRequest(seq: Int, manual: Bool) {
        guard let url = URL(string: targetURLString) else {
            appendLine(.error, "网址无效: \(targetURLString)")
            return
        }
        let tag: Tag = manual ? .manual : .run
        let started = Date()
        let side = stateText()
        appendLine(tag, "第 \(seq)\(manual ? "（手动）" : "/\(totalCount)") 次开始 | GET \(url.absoluteString)")

        // 仅在单次请求期间临时持有，不循环续期，不额外耗电
        var guardTask: UIBackgroundTaskIdentifier = .invalid
        guardTask = UIApplication.shared.beginBackgroundTask(withName: "SingleRequest") { [weak self] in
            self?.finishGuard(guardTask)
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config)

        session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let code = (response as? HTTPURLResponse)?.statusCode
            let bytes = data?.count ?? 0
            let result: String
            if let error = error {
                if !manual { self.failCount += 1 }
                result = "失败 | \(error.localizedDescription) | \(ms)ms"
                self.appendLine(tag, "第 \(seq) 次失败 | \(side) | PID \(self.pid) | \(error.localizedDescription) | \(ms)ms")
            } else {
                if !manual { self.successCount += 1 }
                result = "HTTP \(code ?? -1) | \(bytes)B | \(ms)ms"
                self.appendLine(tag, "第 \(seq) 次完成 | \(side) | PID \(self.pid) | HTTP \(code ?? -1) | \(bytes)B | \(ms)ms")
            }
            self.lastRunAt = Date()
            self.lastRunResult = "\(side) · \(result) · \(self.timeString(Date()))"
            self.finishGuard(guardTask)
            session.finishTasksAndInvalidate()
        }.resume()
    }

    private func finishGuard(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    // MARK: - 日志与启动信息

    func clearLog() {
        logLock.lock()
        try? FileManager.default.removeItem(at: logURL)
        logLock.unlock()
        appendLine(.life, "日志已清空 | PID \(pid)")
    }

    func fullLogText() -> String {
        logLock.lock()
        defer { logLock.unlock() }
        return (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    }

    func recentLines(tags: [String]?, limit: Int = 16) -> [String] {
        var lines = fullLogText().split(separator: "\n").map(String.init)
        if let tags = tags {
            lines = lines.filter { line in tags.contains { line.contains("[\($0)]") } }
        }
        return Array(lines.suffix(limit))
    }

    func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    private func stateText() -> String {
        isBackgroundActive ? "后台" : "前台"
    }

    private func appendLine(_ tag: Tag, _ message: String) {
        let now = Date()
        let line = "\(timeString(now)) | \(stateText()) | [\(tag.rawValue)] | \(message)"
        logLock.lock()
        defer { logLock.unlock() }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data("\(line)\n".utf8))
            try? handle.close()
        } else {
            try? "\(line)\n".write(to: logURL, atomically: true, encoding: .utf8)
        }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: lastLogAtKey)
    }

    private func loadLaunchInfo() {
        if let text = try? String(contentsOf: launchURL, encoding: .utf8) {
            launchCount = (Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) + 1
        } else {
            launchCount = 1
        }
        try? "\(launchCount)\n".write(to: launchURL, atomically: true, encoding: .utf8)

        let ud = UserDefaults.standard
        let prevPid = ud.object(forKey: lastPidKey) as? Int
        let pidChanged = prevPid.map { $0 != Int(pid) } ?? false
        var gapText = "首次安装"
        if let lastLog = ud.object(forKey: lastLogAtKey) as? Double {
            let gap = Int(Date().timeIntervalSince(Date(timeIntervalSince1970: lastLog)))
            if pidChanged, let prev = prevPid {
                gapText = "上次 PID \(prev) → 本次 PID \(pid)（进程已被终止重启），距上次日志 \(gap) 秒"
            } else if gap > 20 {
                gapText = "PID \(pid) 未变，距上次日志 \(gap) 秒（空白期无日志 → 期间被挂起）"
            } else {
                gapText = "PID \(pid) 未变，距上次日志 \(gap) 秒（进程连续存活）"
            }
        } else if pidChanged, let prev = prevPid {
            gapText = "上次 PID \(prev) → 本次 PID \(pid)（进程已被终止重启）"
        }
        ud.set(Int(pid), forKey: lastPidKey)
        lastGapDescription = gapText
        appendLine(.boot, "进程启动 #\(launchCount) | PID \(pid) | \(isBackgroundActive ? "后台启动" : "前台启动") | \(gapText)")
    }
}
