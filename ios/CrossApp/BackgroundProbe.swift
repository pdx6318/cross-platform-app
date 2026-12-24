import AVFoundation
import CoreLocation
import Foundation
import UIKit
import UserNotifications

final class BackgroundProbe: NSObject, CLLocationManagerDelegate {
    static let shared = BackgroundProbe()

    private var audioPlayer: AVAudioPlayer?
    private let locationManager = CLLocationManager()
    private var timer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var logURL: URL { docs.appendingPathComponent("heartbeat.log") }
    private var launchURL: URL { docs.appendingPathComponent("launch.log") }

    private(set) var lastHeartbeat: Date = Date()
    private(set) var heartbeatCount: Int = 0
    private(set) var launchCount: Int = 0
    private(set) var isBackgroundActive: Bool = false
    private(set) var lastLine: String = "尚未记录"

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
    }

    func requestNotificationAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func sendTestNotification() {
        let content = UNMutableNotificationContent()
        content.title = "后台探测 · 手动测试"
        content.body = "通知通道正常，当前 \(timeString(Date()))"
        let req = UNNotificationRequest(identifier: "probe-manual-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func recentLines(limit: Int = 8) -> [String] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(limit).map(String.init).reversed()
    }

    func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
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
        } catch {
            appendLine("音频启动失败: \(error.localizedDescription)")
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
        d.append(u16(1))                  // PCM
        d.append(u16(1))                  // mono
        d.append(u32(sampleRate))
        d.append(u32(sampleRate * 2))     // byte rate
        d.append(u16(2))                  // block align
        d.append(u16(16))                 // bits per sample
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
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        appendLine("定位失败: \(error.localizedDescription)")
    }

    // MARK: - 后台任务 + 心跳

    @objc private func enterBackground() {
        isBackgroundActive = true
        renewBackgroundTask()
        beat()
    }

    @objc private func enterForeground() {
        isBackgroundActive = false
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

    private func startHeartbeat() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.beat()
        }
        beat()
    }

    private func beat() {
        lastHeartbeat = Date()
        heartbeatCount += 1
        let line = "\(timeString(lastHeartbeat)) | \(isBackgroundActive ? "后台" : "前台") | 第 \(heartbeatCount) 次心跳"
        appendLine(line)

        let content = UNMutableNotificationContent()
        content.title = "后台探测 #\(heartbeatCount)"
        content.body = "\(isBackgroundActive ? "后台" : "前台") 心跳 \(timeString(lastHeartbeat))"
        content.sound = nil
        let req = UNNotificationRequest(identifier: "probe-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)",
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func appendLine(_ line: String) {
        lastLine = line
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(("\(line)\n").utf8))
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
        appendLine("启动 #\(launchCount) (\(timeString(Date())))")
    }
}
