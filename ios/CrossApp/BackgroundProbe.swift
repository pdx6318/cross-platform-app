import AVFoundation
import CoreLocation
import Foundation
import UIKit
import UserNotifications

/// 后台保活探测：静音音频 + 持续定位 + 后台任务 + 定时心跳 + 手动/计划访问网址
/// 日志格式：HH:mm:ss | 前台/后台 | [TAG] | 内容
/// 关键判定：进程被划掉后不会有任何日志；重开时 [BOOT] 会计算「距上次心跳的空白时长」
final class BackgroundProbe: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundProbe()

    private enum Tag: String {
        case boot = "BOOT"
        case life = "LIFE"
        case heart = "HEART"
        case task = "TASK"
        case manual = "MANUAL"
        case plan = "PLAN"
        case error = "ERR"
    }

    private let heartbeatInterval: TimeInterval = 15
    private let logLock = NSLock()

    private var audioPlayer: AVAudioPlayer?
    private let locationManager = CLLocationManager()
    private var heartbeatTimer: Timer?
    private var taskTimer: Timer?
    private var planTimer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var logURL: URL { docs.appendingPathComponent("probe.log") }
    private var launchURL: URL { docs.appendingPathComponent("launch.log") }

    private let urlKey = "probe.targetURL"
    private let intervalKey = "probe.taskInterval"
    private let lastBeatKey = "probe.lastBeatAt"
    private let lastPidKey = "probe.lastPid"
    private let planHourKey = "probe.planHour"
    private let planMinuteKey = "probe.planMinute"
    private let planDoneKey = "probe.planDoneDate"

    let pid = getpid()

    private(set) var lastHeartbeat: Date = Date()
    private(set) var heartbeatCount: Int = 0
    private(set) var taskCount: Int = 0
    private(set) var taskSuccessCount: Int = 0
    private(set) var taskFailCount: Int = 0
    private(set) var lastTaskAt: Date?
    private(set) var lastTaskResult: String = "尚未执行"
    private(set) var launchCount: Int = 0
    private(set) var isBackgroundActive: Bool = false
    private(set) var lastGapDescription: String = "—"

    /// 自动纠正常见网址笔误：hthttps:// → https://、缺协议自动补 https://
    private func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("hthttps://") { s = String(s.dropFirst(2)) }
        else if s.hasPrefix("hthttp://") { s = String(s.dropFirst(2)) }
        if !s.hasPrefix("http://") && !s.hasPrefix("https://") && !s.isEmpty {
            s = "https://" + s
        }
        return s
    }

    /// 目标网址（可编辑，自动归一化）
    var targetURLString: String {
        get {
            let s = UserDefaults.standard.string(forKey: urlKey) ?? ""
            return s.isEmpty ? "https://www.baidu.com" : normalizeURL(s)
        }
        set {
            let fixed = normalizeURL(newValue)
            UserDefaults.standard.set(fixed, forKey: urlKey)
            appendLine(.life, "目标网址设为 \(fixed)\(fixed != newValue.trimmingCharacters(in: .whitespacesAndNewlines) ? "（已自动纠正输入）" : "")")
        }
    }

    private var targetURL: URL? {
        URL(string: targetURLString)
    }

    /// 自动访问间隔（秒），默认 30 秒
    var taskInterval: TimeInterval {
        get {
            let v = UserDefaults.standard.double(forKey: intervalKey)
            return [15, 30, 60].contains(v) ? v : 30
        }
        set {
            guard [15, 30, 60].contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: intervalKey)
            scheduleTaskTimer()
            appendLine(.life, "自动访问间隔调整为 \(Int(newValue)) 秒")
        }
    }

    /// 计划访问时间点（小时、分钟），nil 表示未设置
    var planTime: (hour: Int, minute: Int)? {
        let d = UserDefaults.standard
        guard d.object(forKey: planHourKey) != nil else { return nil }
        return (d.integer(forKey: planHourKey), d.integer(forKey: planMinuteKey))
    }

    override init() {
        super.init()
        // 若进程在后台被系统拉起，正确初始化后台状态，避免日志误标「前台」
        isBackgroundActive = UIApplication.shared.applicationState == .background
        loadLaunchInfo()
        NotificationCenter.default.addObserver(self, selector: #selector(enterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enterForeground),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func start() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        startSilentAudio()
        startLocation()
        startHeartbeat()
        scheduleTaskTimer()
        startPlanWatcher()
    }

    func requestNotificationAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            self.appendLine(.life, "通知权限: \(granted ? "已允许" : "未允许")")
        }
    }

    func sendTestNotification() {
        notify(title: "探测 · 手动测试", body: "通知通道正常，\(timeString(Date()))")
        appendLine(.life, "手动测试通知已发送")
    }

    /// 手动点一次：访问目标网址，日志标记 [MANUAL]
    func manualAccess() {
        performNetworkTask(tag: .manual)
    }

    /// 设置计划访问时间点（到点访问一次目标网址，日志标记 [PLAN]；需 App 进程存活）
    func setPlan(hour: Int, minute: Int) {
        UserDefaults.standard.set(hour, forKey: planHourKey)
        UserDefaults.standard.set(minute, forKey: planMinuteKey)
        UserDefaults.standard.removeObject(forKey: planDoneKey)
        appendLine(.life, "计划访问时间设为 \(String(format: "%02d:%02d", hour, minute))（需进程存活）")
    }

    func clearPlan() {
        UserDefaults.standard.removeObject(forKey: planHourKey)
        UserDefaults.standard.removeObject(forKey: planMinuteKey)
        UserDefaults.standard.removeObject(forKey: planDoneKey)
        appendLine(.life, "已取消计划访问时间")
    }

    func clearLog() {
        logLock.lock()
        try? FileManager.default.removeItem(at: logURL)
        logLock.unlock()
        appendLine(.life, "日志已清空，PID \(pid)")
    }

    func fullLogText() -> String {
        logLock.lock()
        defer { logLock.unlock() }
        return (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    }

    /// 按标签过滤日志，返回最近 limit 条（时间正序，便于阅读）
    func recentLines(tags: [String]?, limit: Int = 12) -> [String] {
        let text = fullLogText()
        var lines = text.split(separator: "\n").map(String.init)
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

    // MARK: - 静音音频保活（UIBackgroundModes: audio）

    private func startSilentAudio() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: makeSilenceWAV())
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            appendLine(.life, "静音音频已启动")
        } catch {
            appendLine(.error, "音频启动失败: \(error.localizedDescription)")
        }
    }

    private func makeSilenceWAV() -> Data {
        let sampleRate: UInt32 = 44100
        let dataSize: UInt32 = sampleRate * 2
        var d = Data()
        d.append("RIFF".data(using: .ascii)!)
        d.append(u32(36 + dataSize))
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!)
        d.append(u32(16))
        d.append(u16(1))
        d.append(u16(1))
        d.append(u32(sampleRate))
        d.append(u32(sampleRate * 2))
        d.append(u16(2))
        d.append(u16(16))
        d.append("data".data(using: .ascii)!)
        d.append(u32(dataSize))
        d.append(Data(count: Int(dataSize)))
        return d
    }

    private func u32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }

    private func u16(_ v: UInt16) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff)])
    }

    // MARK: - 持续定位保活（UIBackgroundModes: location）

    private func startLocation() {
        locationManager.delegate = self
        locationManager.requestAlwaysAuthorization()
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.startUpdatingLocation()
        appendLine(.life, "持续定位已启动")
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        appendLine(.life, "定位权限: \(status == .authorizedAlways ? "始终允许" : status == .authorizedWhenInUse ? "使用期间" : "未允许")")
        if status == .authorizedAlways || status == .authorizedWhenInUse {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        appendLine(.error, "定位失败: \(error.localizedDescription)")
    }

    // MARK: - 生命周期与后台任务

    @objc private func enterBackground() {
        isBackgroundActive = true
        renewBackgroundTask()
        appendLine(.life, "进入后台 | PID \(pid)")
        beat()
    }

    @objc private func enterForeground() {
        isBackgroundActive = false
        appendLine(.life, "回到前台 | PID \(pid)")
        beat()
    }

    private func renewBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "BackgroundProbe") { [weak self] in
            self?.renewBackgroundTask()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self = self, self.isBackgroundActive else { return }
            self.renewBackgroundTask()
        }
    }

    // MARK: - 每 15 秒心跳

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: heartbeatInterval, repeats: true) { [weak self] _ in
            self?.beat()
        }
        beat()
    }

    private func beat() {
        lastHeartbeat = Date()
        UserDefaults.standard.set(lastHeartbeat.timeIntervalSince1970, forKey: lastBeatKey)
        heartbeatCount += 1
        appendLine(.heart, "心跳 #\(heartbeatCount) 正常 | PID \(pid)")
        notify(title: "[HEART] 心跳 #\(heartbeatCount)",
               body: "\(stateText()) · \(timeString(lastHeartbeat)) · PID \(pid)")
    }

    // MARK: - 自动定时访问（每 30 秒）

    private func scheduleTaskTimer() {
        taskTimer?.invalidate()
        let interval = taskInterval
        taskTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.performNetworkTask(tag: .task)
        }
        appendLine(.life, "自动访问已启动，每 \(Int(interval)) 秒访问 \(targetURLString)")
    }

    // MARK: - 计划时间点访问（HH:mm）

    private func startPlanWatcher() {
        planTimer?.invalidate()
        planTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkPlan()
        }
    }

    private func checkPlan() {
        guard let plan = planTime else { return }
        let now = Date()
        let cal = Calendar.current
        let comp = cal.dateComponents([.year, .month, .day], from: now)
        let todayKey = String(format: "%04d-%02d-%02d", comp.year ?? 0, comp.month ?? 0, comp.day ?? 0)
        guard UserDefaults.standard.string(forKey: planDoneKey) != todayKey else { return }
        guard let fireDate = cal.date(from: DateComponents(
            year: comp.year, month: comp.month, day: comp.day,
            hour: plan.hour, minute: plan.minute, second: 0
        )), now >= fireDate else { return }
        UserDefaults.standard.set(todayKey, forKey: planDoneKey)
        let planned = String(format: "%02d:%02d", plan.hour, plan.minute)
        appendLine(.life, "到达计划时间 \(planned)，触发 [PLAN] 访问")
        performNetworkTask(tag: .plan)
    }

    // MARK: - 统一网络访问执行

    private func performNetworkTask(tag: Tag) {
        guard let url = targetURL else {
            appendLine(.error, "\(tag.rawValue) 网址无效: \(targetURLString)")
            return
        }
        taskCount += 1
        let seq = taskCount
        let started = Date()
        let state = stateText()
        appendLine(tag, "任务 #\(seq) 开始 | GET \(url.absoluteString)")

        var guardTask: UIBackgroundTaskIdentifier = .invalid
        guardTask = UIApplication.shared.beginBackgroundTask(withName: "ProbeNetworkTask") { [weak self] in
            self?.finishGuardTask(guardTask)
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config)

        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let httpCode = (response as? HTTPURLResponse)?.statusCode
            let bytes = data?.count ?? 0

            let result: String
            if let error = error {
                self.taskFailCount += 1
                result = "失败 | \(error.localizedDescription) | \(ms)ms"
                self.appendLine(tag, "任务 #\(seq) 失败 | \(state) | \(error.localizedDescription) | \(ms)ms")
            } else {
                self.taskSuccessCount += 1
                result = "HTTP \(httpCode ?? -1) | \(bytes)B | \(ms)ms"
                self.appendLine(tag, "任务 #\(seq) 完成 | \(state) | HTTP \(httpCode ?? -1) | \(bytes)B | \(ms)ms")
            }
            self.lastTaskAt = Date()
            self.lastTaskResult = "\(state) · [\(tag.rawValue)] #\(seq) · \(result)"
            self.notify(title: "[\(tag.rawValue)] 访问 #\(seq)",
                        body: "\(state) · \(result) · \(self.timeString(Date())) · PID \(self.pid)")
            self.finishGuardTask(guardTask)
            session.finishTasksAndInvalidate()
        }
        task.resume()
    }

    private func finishGuardTask(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil
        let req = UNNotificationRequest(identifier: "probe-\(UUID().uuidString)",
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - 日志与启动信息

    private func appendLine(_ tag: Tag, _ message: String) {
        let line = "\(timeString(Date())) | \(stateText()) | [\(tag.rawValue)] | \(message)"
        logLock.lock()
        defer { logLock.unlock() }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data("\(line)\n".utf8))
            try? handle.close()
        } else {
            try? "\(line)\n".write(to: logURL, atomically: true, encoding: .utf8)
        }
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
        if let lastBeat = ud.object(forKey: lastBeatKey) as? Double {
            let gap = Int(Date().timeIntervalSince(Date(timeIntervalSince1970: lastBeat)))
            if pidChanged, let prev = prevPid {
                gapText = "上次 PID \(prev) → 本次 PID \(pid)（进程已被终止重启），距上次心跳 \(gap) 秒"
            } else if gap > 20 {
                gapText = "PID \(pid) 未变，距上次心跳 \(gap) 秒（空白期无日志 → 期间被挂起）"
            } else {
                gapText = "PID \(pid) 未变，距上次心跳 \(gap) 秒（进程连续存活）"
            }
        } else if pidChanged, let prev = prevPid {
            gapText = "上次 PID \(prev) → 本次 PID \(pid)（进程已被终止重启）"
        }
        ud.set(Int(pid), forKey: lastPidKey)
        lastGapDescription = gapText
        appendLine(.boot, "进程启动 #\(launchCount) | PID \(pid) | \(isBackgroundActive ? "后台启动" : "前台启动") | \(gapText)")
    }
}
