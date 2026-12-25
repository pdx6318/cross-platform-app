import AVFoundation
import CoreLocation
import Foundation
import UIKit
import UserNotifications

/// 后台保活探测：静音音频 + 持续定位 + 后台任务 + 定时心跳 + 定时访问百度
/// 日志格式：HH:mm:ss | 前台/后台 | [TAG] | 内容（含 PID，便于判断是否被系统重启）
final class BackgroundProbe: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundProbe()

    private enum Tag {
        static let boot = "BOOT"
        static let life = "LIFE"
        static let heart = "HEART"
        static let task = "TASK"
        static let error = "ERR"
    }

    private let targetURL = URL(string: "https://www.baidu.com")!
    private let heartbeatInterval: TimeInterval = 15
    private let logLock = NSLock()

    private var audioPlayer: AVAudioPlayer?
    private let locationManager = CLLocationManager()
    private var heartbeatTimer: Timer?
    private var taskTimer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var activeRequestTasks: [UIBackgroundTaskIdentifier] = []

    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var logURL: URL { docs.appendingPathComponent("probe.log") }
    private var launchURL: URL { docs.appendingPathComponent("launch.log") }
    private let intervalKey = "probe.taskInterval"

    private(set) var lastHeartbeat: Date = Date()
    private(set) var heartbeatCount: Int = 0
    private(set) var taskCount: Int = 0
    private(set) var taskSuccessCount: Int = 0
    private(set) var taskFailCount: Int = 0
    private(set) var lastTaskAt: Date?
    private(set) var lastTaskResult: String = "尚未执行"
    private(set) var launchCount: Int = 0
    private(set) var isBackgroundActive: Bool = false
    private let pid = getpid()

    /// 定时访问百度的间隔（秒），默认 30 秒，可切换 15 / 30 / 60
    var taskInterval: TimeInterval {
        get {
            let v = UserDefaults.standard.double(forKey: intervalKey)
            return [15, 30, 60].contains(v) ? v : 30
        }
        set {
            guard [15, 30, 60].contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: intervalKey)
            scheduleTaskTimer()
            appendLine(.life, "网络任务间隔调整为 \(Int(newValue)) 秒")
        }
    }

    override init() {
        super.init()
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

    /// 手动立刻访问一次百度
    func runTaskNow() {
        performNetworkTask()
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
    func recentLines(tag: String? = nil, limit: Int = 12) -> [String] {
        guard let tag = tag else { return recentLines(tags: nil, limit: limit) }
        return recentLines(tags: [tag], limit: limit)
    }

    /// 按多个标签过滤日志，返回最近 limit 条（时间正序）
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

    /// 生成 1 秒 44.1kHz 16bit 单声道静音 WAV，避免额外资源文件依赖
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
        appendLine(.life, "进入后台")
        beat()
    }

    @objc private func enterForeground() {
        isBackgroundActive = false
        appendLine(.life, "回到前台")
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
        heartbeatCount += 1
        appendLine(.heart, "心跳 #\(heartbeatCount) 正常")
        notify(title: "[HEART] 心跳 #\(heartbeatCount)",
               body: "\(stateText()) · \(timeString(lastHeartbeat)) · PID \(pid)")
    }

    // MARK: - 到点访问百度

    private func scheduleTaskTimer() {
        taskTimer?.invalidate()
        let interval = taskInterval
        taskTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.performNetworkTask()
        }
        appendLine(.life, "定时网络任务已启动，每 \(Int(interval)) 秒访问 \(targetURL.absoluteString)")
    }

    private func performNetworkTask() {
        taskCount += 1
        let seq = taskCount
        let started = Date()
        let state = stateText()
        appendLine(.task, "任务 #\(seq) 开始 | GET \(targetURL.absoluteString)")

        // 用临时后台任务包裹网络请求，降低后台被挂起导致中断的概率
        var guardTask: UIBackgroundTaskIdentifier = .invalid
        guardTask = UIApplication.shared.beginBackgroundTask(withName: "ProbeNetworkTask") { [weak self] in
            self?.finishGuardTask(guardTask)
        }
        activeRequestTasks.append(guardTask)

        var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config)

        let task = session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            let elapsed = Date().timeIntervalSince(started)
            let ms = Int(elapsed * 1000)
            let httpCode = (response as? HTTPURLResponse)?.statusCode
            let bytes = data?.count ?? 0

            var result: String
            if let error = error {
                self.taskFailCount += 1
                result = "失败 | \(error.localizedDescription) | \(ms)ms"
                self.appendLine(.task, "任务 #\(seq) 失败 | \(state) | \(error.localizedDescription) | \(ms)ms")
            } else {
                self.taskSuccessCount += 1
                result = "HTTP \(httpCode ?? -1) | \(bytes)B | \(ms)ms"
                self.appendLine(.task, "任务 #\(seq) 完成 | \(state) | HTTP \(httpCode ?? -1) | \(bytes)B | \(ms)ms")
            }
            self.lastTaskAt = Date()
            self.lastTaskResult = "\(state) · 任务 #\(seq) · \(result)"
            self.notify(title: "[TASK] 百度访问 #\(seq)",
                        body: "\(state) · \(result) · \(self.timeString(Date())) · PID \(self.pid)")
            self.finishGuardTask(guardTask)
            session.finishTasksAndInvalidate()
        }
        task.resume()
    }

    private func finishGuardTask(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        activeRequestTasks.removeAll { $0 == identifier }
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

    private func appendLine(_ tag: String, _ message: String) {
        let line = "\(timeString(Date())) | \(stateText()) | [\(tag)] | \(message)"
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
        appendLine(.boot, "进程启动 #\(launchCount) | PID \(pid) | \(UIDevice.current.systemVersion)")
    }
}
