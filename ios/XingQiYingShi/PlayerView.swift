import SwiftUI
import AVKit
import AVFoundation

// 屏幕翻转控制：全屏播放时允许按设备方向翻转（设置-播放下载-屏幕翻转，默认开启）
final class OrientationState {
    static let shared = OrientationState()
    var allowLandscape = false
}

enum OrientationLock {
    static func set(allowLandscape: Bool) {
        OrientationState.shared.allowLandscape = allowLandscape
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: allowLandscape ? .allButUpsideDown : .portrait))
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
}

// 全局播放器注册表：页面退出时强制暂停所有存活播放器
// 根因：SwiftUI 对 UIViewControllerRepresentable 的 dismantle 在导航 pop 时不保证回调，
// AVPlayer 会继续持有音频会话在后台出声；连续打开多部影片会叠加多个实例。
// makeUIViewController 注册、dismantle 注销；DetailView/LocalPlayerView onDisappear 兜底 pauseAll。
final class PlayerRegistry {
    static let shared = PlayerRegistry()
    private var players: [WeakPlayer] = []

    private struct WeakPlayer {
        weak var player: AVPlayer?
    }

    func register(_ player: AVPlayer) {
        purge()
        players.append(WeakPlayer(player: player))
    }

    func unregister(_ player: AVPlayer) {
        players.removeAll { $0.player === player }
    }

    /// 暂停当前全部存活播放器（页面退出兜底）
    func pauseAll() {
        purge()
        players.forEach { $0.player?.pause() }
    }

    private func purge() {
        players.removeAll { $0.player == nil }
    }
}

// 播放器：可嵌入（详情页顶部）也可全屏覆盖使用
// - headers：解析接口下发的 Referer/UA 等防盗链请求头
// - paused：由外部控制暂停/恢复（进全屏时暂停内嵌实例，退全屏恢复），只在布尔变化时干预，不干扰用户手动暂停
// - onEnded：本集播完回调（入参是播完那一集的 URL，用于精确衔接下一集）
// - onProgress：播放进度 0~1，供详情页在播到一半时后台预取/预缓存下一集
//
// v0.2.6 关键修复：换集时不再靠 SwiftUI .id 重建整个 AVPlayerViewController，
// 而是在 updateUIViewController 里 replaceCurrentItem 原地换源。
// 根因：点 AVPlayerViewController 左上角系统全屏按钮时，VC 由系统全屏 window 呈现，
// SwiftUI 不管理这个 presentation；旧版换集改变 .id → dismantleUIViewController → vc.player = nil，
// 系统全屏画面残留成黑屏并停在上一集末尾，既看不到下一集也收不到播完通知。
// 原地换源后，系统全屏与自定义全屏都能无缝接下一集。
struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    var headers: [String: String] = [:]
    var paused = false
    var onEnded: ((URL) -> Void)? = nil
    var onProgress: ((Double) -> Void)? = nil

    final class Coord {
        var lastPaused = false
        var lastURL: URL?
        var lastHeaders: [String: String] = [:]
        var endObserver: NSObjectProtocol?
        var timeObserver: Any?
        var onEnded: ((URL) -> Void)?
        var onProgress: ((Double) -> Void)?
    }
    func makeCoordinator() -> Coord { Coord() }

    /// 构造可播放 item（带防盗链请求头）
    private func makeItem(url: URL, headers: [String: String]) -> AVPlayerItem {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
    }

    /// 给当前 item 挂播完通知；必须用系统常量 AVPlayerItem.didPlayToEndTimeNotification
    private func attachEndObserver(item: AVPlayerItem, context: Context) {
        if let ob = context.coordinator.endObserver {
            NotificationCenter.default.removeObserver(ob)
            context.coordinator.endObserver = nil
        }
        // 根因：0.2.0 手写字符串 "AVPlayerItemDidPlayToEndTime" 少了 Notification 后缀，
        // 与系统通知名不相等 → 回调永远收不到 → 播完自动下一集不生效
        let coord = context.coordinator
        context.coordinator.endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak coord] note in
            guard let coord = coord, !coord.lastPaused else { return }
            guard let ended = (note.object as? AVPlayerItem)?.asset as? AVURLAsset else { return }
            coord.onEnded?(ended.url)
        }
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let item = makeItem(url: url, headers: headers)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true

        // 允许后台播放：切到后台时继续播放声音
        if UserDefaults.standard.bool(forKey: "backgroundPlay") {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        // 缓冲全片：播放时继续缓冲当前点播整集
        if UserDefaults.standard.bool(forKey: "fullEpisodeBuffer") {
            Task { @MainActor in
                if let dur = try? await item.asset.load(.duration).seconds, dur.isFinite, dur > 0 {
                    item.preferredForwardBufferDuration = dur
                }
            }
        }
        context.coordinator.onEnded = onEnded
        context.coordinator.onProgress = onProgress
        context.coordinator.lastURL = url
        context.coordinator.lastHeaders = headers
        attachEndObserver(item: item, context: context)

        // 每 1 秒上报一次播放进度，用于半集时后台预取下一集
        let coord = context.coordinator
        context.coordinator.timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main
        ) { [weak coord] time in
            guard let coord = coord, !coord.lastPaused else { return }
            let dur = player.currentItem?.duration.seconds ?? 0
            guard dur.isFinite, dur > 0 else { return }
            let p = min(max(time.seconds / dur, 0), 1)
            coord.onProgress?(p)
        }

        vc.player = player
        vc.videoGravity = .resizeAspect
        vc.showsPlaybackControls = true
        PlayerRegistry.shared.register(player)
        context.coordinator.lastPaused = paused
        if !paused { player.playImmediately(atRate: 1.0) }
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        guard let p = vc.player else { return }
        let coord = context.coordinator
        coord.onEnded = onEnded
        coord.onProgress = onProgress

        // 换集/换线路：原地替换 item，保留同一个 AVPlayer 与 AVPlayerViewController（系统全屏不会掉）
        if coord.lastURL != url || coord.lastHeaders != headers {
            coord.lastURL = url
            coord.lastHeaders = headers
            let newItem = makeItem(url: url, headers: headers)
            attachEndObserver(item: newItem, context: context)
            p.replaceCurrentItem(with: newItem)
            if UserDefaults.standard.bool(forKey: "fullEpisodeBuffer") {
                Task { @MainActor in
                    if let dur = try? await newItem.asset.load(.duration).seconds, dur.isFinite, dur > 0 {
                        newItem.preferredForwardBufferDuration = dur
                    }
                }
            }
            if !paused { p.playImmediately(atRate: 1.0) }
        }
        if coord.lastPaused != paused {
            coord.lastPaused = paused
            if paused { p.pause() } else { p.play() }
        }
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coord) {
        if let ob = coordinator.endObserver {
            NotificationCenter.default.removeObserver(ob)
        }
        if let to = coordinator.timeObserver, let p = vc.player {
            p.removeTimeObserver(to)
        }
        vc.player?.pause()
        if let p = vc.player { PlayerRegistry.shared.unregister(p) }
        vc.player = nil
    }
}

// 全屏沉浸播放（对齐安卓：黑底、无状态栏、自带控制条、返回按钮）
// - 屏幕翻转开启时允许横竖屏旋转；退出全屏恢复竖屏
// - 订阅 PlaySession：换集时片源/标题/加载提示实时刷新
struct FullScreenPlayer: View {
    @ObservedObject var session: PlaySession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let m = session.media {
                PlayerView(url: m.url, headers: m.headers, paused: false,
                           onEnded: { session.onEnded?($0) },
                           onProgress: { session.onProgress?($0) })
                    .ignoresSafeArea()
            }

            // 自动衔接下一集时的加载提示（覆盖在黑屏上，不挡触摸）
            if let hint = session.hint {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.92))
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .allowsHitTesting(false)
            }

            // 顶部返回条（半透明，覆盖在播放器上）
            HStack(spacing: 6) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                Text(session.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .background(
                LinearGradient(colors: [.black.opacity(0.55), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            if UserDefaults.standard.object(forKey: "screenFlip") == nil
                || UserDefaults.standard.bool(forKey: "screenFlip") {
                OrientationLock.set(allowLandscape: true)
            }
        }
        .onDisappear {
            OrientationLock.set(allowLandscape: false)
        }
    }
}
