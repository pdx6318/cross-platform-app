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

// 内嵌播放器 VC：屏蔽 AVPlayerViewController 自带的系统全屏入口（v0.2.8）
// 自定义全屏按钮由 DetailView 放在左上角；长按画面 2× 加速、按住下滑锁定 2×（v0.2.9）
final class InlinePlayerVC: AVPlayerViewController, UIGestureRecognizerDelegate {
    weak var session: PlaySession?
    private var speedPress: UILongPressGestureRecognizer?
    private var originalRate: Float?
    private var speedBadge: UIButton?
    private var pressStart: CGPoint = .zero

    override func viewDidLoad() {
        super.viewDidLoad()
        // 私有开关双保险：部分 iOS 版本支持 setAllowsFullScreen:，直接禁用系统全屏
        for name in ["setAllowsFullScreen:", "_setAllowsFullScreen:"] {
            let sel = NSSelectorFromString(name)
            if responds(to: sel) { perform(sel, with: false) }
        }
        hideFullScreenControls()
        setupSpeedPress()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        hideFullScreenControls()
        if let badge = speedBadge {
            let w: CGFloat = 210
            badge.frame = CGRect(x: max((view.bounds.width - w) / 2, 54), y: 14, width: w, height: 30)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hideFullScreenControls()
        DispatchQueue.main.async { [weak self] in self?.hideFullScreenControls() }
        if session?.speedLocked == true { showSpeedBadge(locked: true) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 锁定态跨内嵌/全屏保留，只有临时长按才在离开时恢复
        if session?.speedLocked != true { restoreSpeed() }
    }

    private func restoreSpeed() {
        if let r = originalRate { player?.rate = r }
        originalRate = nil
        speedBadge?.isHidden = true
    }

    private func showSpeedBadge(locked: Bool) {
        speedBadge?.setTitle(locked ? "2× 已锁定 · 点此恢复" : "2× 加速中 · 下滑锁定", for: .normal)
        speedBadge?.isHidden = false
    }

    /// 点击提示条解除 2× 锁定，恢复原来的倍速
    @objc private func unlockSpeed() {
        session?.speedLocked = false
        if let r = session?.speedOriginalRate, let p = player { p.rate = r }
        originalRate = nil
        speedBadge?.isHidden = true
    }

    // MARK: - 长按画面 2× 加速，按住下滑锁定 2×（有提示）
    private func setupSpeedPress() {
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleSpeedPress(_:)))
        lp.minimumPressDuration = 0.25
        // 允许按住下滑足够距离来触发锁定，避免移动超过阈值被系统判为取消
        lp.allowableMovement = 1000
        lp.cancelsTouchesInView = false
        lp.delegate = self
        view.addGestureRecognizer(lp)
        speedPress = lp

        let badge = UIButton(type: .custom)
        badge.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        badge.setTitleColor(.white, for: .normal)
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        badge.layer.cornerRadius = 15
        badge.clipsToBounds = true
        badge.isHidden = true
        badge.addTarget(self, action: #selector(unlockSpeed), for: .touchUpInside)
        view.addSubview(badge)
        speedBadge = badge
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 与系统的点按显示控制条等手势并存，不影响原有操作
        return true
    }

    @objc private func handleSpeedPress(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard let p = player, p.rate > 0 else { return }
            if session?.speedLocked == true {
                showSpeedBadge(locked: true)
                return
            }
            pressStart = g.location(in: view)
            originalRate = p.rate
            session?.speedOriginalRate = p.rate
            p.rate = 2.0
            showSpeedBadge(locked: false)
        case .changed:
            guard session?.speedLocked != true else { return }
            let loc = g.location(in: view)
            let dy = loc.y - pressStart.y
            let dx = loc.x - pressStart.x
            // 按住下滑超过 40pt 即锁定 2× 加速，松手不恢复
            if dy >= 40, abs(dy) > abs(dx) * 1.2 {
                session?.speedLocked = true
                originalRate = nil
                player?.rate = 2.0
                showSpeedBadge(locked: true)
            }
        case .ended, .cancelled, .failed:
            if session?.speedLocked == true {
                showSpeedBadge(locked: true)
            } else {
                restoreSpeed()
            }
        default:
            break
        }
    }

    /// 拦截系统全屏呈现（双击画面或残留手势触发时也不会进入黑屏系统全屏）
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool,
                          completion: (() -> Void)? = nil) {
        let cls = String(describing: type(of: viewControllerToPresent)).lowercased()
        if cls.contains("fullscreen") { completion?(); return }
        super.present(viewControllerToPresent, animated: flag, completion: completion)
    }

    /// 递归隐藏控制条里的系统全屏按钮（AVButton / FullscreenButton / 全屏）
    func hideFullScreenControls() {
        func walk(_ v: UIView) {
            for sub in v.subviews {
                let cls = String(describing: type(of: sub)).lowercased()
                let ident = (sub.accessibilityIdentifier ?? "").lowercased()
                let label = (sub.accessibilityLabel ?? "").lowercased()
                let isFull = cls.contains("fullscreen")
                    || ident.contains("fullscreen")
                    || label.contains("full screen")
                    || label.contains("全屏")
                // 仅隐藏按钮级小视图，避免误伤整个控制条容器
                if isFull, sub.frame.width <= 120, sub.frame.height <= 120 {
                    sub.isHidden = true
                    sub.alpha = 0
                    sub.isUserInteractionEnabled = false
                }
                walk(sub)
            }
        }
        walk(view)
    }
}

// 播放器：内嵌与自定义全屏共享同一个 AVPlayer（session.player）
// - 点右上角自定义全屏不会暂停、不会从头播，进度与播放状态完全连续
// - 换集用 replaceCurrentItem 原地换源，全屏播放不被销毁
// - headers：解析接口下发的 Referer/UA 等防盗链请求头
// - onEnded：本集播完回调（入参是播完那一集的 URL，用于精确衔接下一集）
// - onProgress：播放进度 0~1，供详情页在播到一半时后台预缓存下一集
struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    var headers: [String: String] = [:]
    var paused = false
    var session: PlaySession? = nil
    var active = true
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
        var sharedPlayer: AVPlayer?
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
        // 根因：0.2.0 手写字符串 "AVPlayerItemDidPlayToEndTime" 少了 Notification 后缀
        let coord = context.coordinator
        context.coordinator.endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak coord] note in
            guard let coord = coord, !coord.lastPaused else { return }
            guard let ended = (note.object as? AVPlayerItem)?.asset as? AVURLAsset else { return }
            coord.onEnded?(ended.url)
        }
    }

    /// 全片缓冲 + 后台播放配置
    private func applyPlaybackOptions(player: AVPlayer, item: AVPlayerItem) {
        if UserDefaults.standard.bool(forKey: "backgroundPlay") {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        if UserDefaults.standard.bool(forKey: "fullEpisodeBuffer") {
            Task { @MainActor in
                if let dur = try? await item.asset.load(.duration).seconds, dur.isFinite, dur > 0 {
                    item.preferredForwardBufferDuration = dur
                }
            }
        }
    }

    /// 每秒上报播放进度，用于半集时后台预取下一集
    private func attachTimeObserver(player: AVPlayer, context: Context) {
        if let to = context.coordinator.timeObserver { player.removeTimeObserver(to) }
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
    }

    func makeUIViewController(context: Context) -> InlinePlayerVC {
        let vc = InlinePlayerVC()
        vc.session = session
        let player: AVPlayer
        if let s = session, let existing = s.player {
            player = existing
            if let item = player.currentItem {
                attachEndObserver(item: item, context: context)
                applyPlaybackOptions(player: player, item: item)
            }
        } else {
            let item = makeItem(url: url, headers: headers)
            let p = AVPlayer(playerItem: item)
            p.automaticallyWaitsToMinimizeStalling = true
            if let s = session {
                s.player = p
                context.coordinator.sharedPlayer = p
                PlayerRegistry.shared.register(p)
            }
            player = p
            attachEndObserver(item: item, context: context)
            applyPlaybackOptions(player: player, item: item)
        }
        context.coordinator.onEnded = onEnded
        context.coordinator.onProgress = onProgress
        context.coordinator.lastURL = url
        context.coordinator.lastHeaders = headers
        context.coordinator.lastPaused = session == nil ? paused : false
        attachTimeObserver(player: player, context: context)

        vc.player = active ? player : nil
        vc.videoGravity = .resizeAspect
        vc.showsPlaybackControls = true
        if context.coordinator.sharedPlayer == nil && session == nil {
            PlayerRegistry.shared.register(player)
        }
        if !context.coordinator.lastPaused { player.playImmediately(atRate: 1.0) }
        vc.hideFullScreenControls()
        return vc
    }

    func updateUIViewController(_ vc: InlinePlayerVC, context: Context) {
        let coord = context.coordinator
        coord.onEnded = onEnded
        coord.onProgress = onProgress

        if let s = session, let p = s.player {
            // 共享模式：只切换「哪个 VC 显示这个播放器」，绝不 pause，进度完全连续
            if active {
                if vc.player !== p { vc.player = p }
            } else if vc.player != nil {
                vc.player = nil
            }
            coord.lastPaused = false
            let curURL = (p.currentItem?.asset as? AVURLAsset)?.url
            if curURL != url || coord.lastHeaders != headers {
                coord.lastURL = url
                coord.lastHeaders = headers
                let newItem = makeItem(url: url, headers: headers)
                attachEndObserver(item: newItem, context: context)
                applyPlaybackOptions(player: p, item: newItem)
                p.replaceCurrentItem(with: newItem)
                p.playImmediately(atRate: 1.0)
            }
            return
        }

        // 独立模式（无 session）：维持原地换源，兼容系统全屏
        guard let p = vc.player else { return }
        if coord.lastURL != url || coord.lastHeaders != headers {
            coord.lastURL = url
            coord.lastHeaders = headers
            let newItem = makeItem(url: url, headers: headers)
            attachEndObserver(item: newItem, context: context)
            applyPlaybackOptions(player: p, item: newItem)
            p.replaceCurrentItem(with: newItem)
            if !paused { p.playImmediately(atRate: 1.0) }
        }
        if coord.lastPaused != paused {
            coord.lastPaused = paused
            if paused { p.pause() } else { p.play() }
        }
    }

    static func dismantleUIViewController(_ vc: InlinePlayerVC, coordinator: Coord) {
        if let ob = coordinator.endObserver {
            NotificationCenter.default.removeObserver(ob)
        }
        let player = coordinator.sharedPlayer ?? vc.player
        if let to = coordinator.timeObserver, let p = player {
            p.removeTimeObserver(to)
        }
        // 共享播放器由 PlaySession 持有，退出单个 VC 时只摘掉 VC 绑定，不暂停、不注销
        if coordinator.sharedPlayer == nil {
            vc.player?.pause()
            if let p = vc.player { PlayerRegistry.shared.unregister(p) }
        }
        vc.player = nil
    }
}

// 全屏沉浸播放（对齐安卓：黑底、无状态栏、自带控制条、返回按钮）
// - 订阅 PlaySession：复用同一个 AVPlayer 与标题/加载提示，换集/进全屏全程不中断
struct FullScreenPlayer: View {
    @ObservedObject var session: PlaySession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let m = session.media {
                PlayerView(url: m.url, headers: m.headers, session: session, active: true,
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.filmTitle.isEmpty ? session.title : session.filmTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if !session.epTitle.isEmpty {
                        Text(session.epTitle)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }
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
