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

    /// 横屏视频进全屏直接转到横屏（退出全屏时由 set(allowLandscape: false) 恢复竖屏）
    static func forceLandscape() {
        OrientationState.shared.allowLandscape = true
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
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

// 倍速快进提示状态（对齐红果短剧：长按 2×，上滑锁定，锁定后下滑，松手才退出）
enum SpeedHUDState: Equatable {
    case none
    case pressing
    case locked
    case pendingExit
}

// 倍速提示：轻透胶囊 + 底部「2.0 倍速快进中」，不铺黑底挡画面；内嵌与全屏共用
// 对齐红果：锁定倍速后提示停留约 2 秒慢慢淡出（倍速保持不变），再按住/准备退出时重新出现
struct SpeedOverlay: View {
    @ObservedObject var session: PlaySession
    var compact = false
    @State private var hintVisible = true
    @State private var fadeTask: Task<Void, Never>? = nil

    private var hintText: String {
        switch session.speedState {
        case .locked: return "下滑退出倍速"
        case .pendingExit: return "松手退出倍速"
        default: return "上滑锁定倍速"
        }
    }

    private var hintIcon: String {
        session.speedState == .pressing ? "chevron.up" : "chevron.down"
    }

    var body: some View {
        Group {
            if session.speedState != .none {
                VStack(spacing: compact ? 6 : 10) {
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Image(systemName: hintIcon)
                            .font(.system(size: 12, weight: .semibold))
                        Text(hintText)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.white.opacity(0.22), in: Capsule())
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    HStack(spacing: 5) {
                        Image(systemName: "forward.fill").font(.system(size: 11))
                        Text("2.0").font(.system(size: 15, weight: .bold)).foregroundColor(.orange)
                        Text("倍速快进中").font(.system(size: 14, weight: .medium)).foregroundColor(.white)
                    }
                    .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
                    .padding(.bottom, compact ? 6 : 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(hintVisible ? 1 : 0)
                .animation(.easeOut(duration: 0.6), value: hintVisible)
                .allowsHitTesting(false)
            }
        }
        .onChange(of: session.speedState) { st in
            fadeTask?.cancel()
            switch st {
            case .locked:
                // 锁定：提示先显示，2 秒后淡出（倍速不变）
                hintVisible = true
                fadeTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    hintVisible = false
                }
            case .pressing, .pendingExit:
                // 按住中 / 准备退出：提示保持可见
                hintVisible = true
            case .none:
                // 复位，供下一次长按重新显示
                hintVisible = true
            }
        }
    }
}

// 内嵌播放器 VC：屏蔽 AVPlayerViewController 自带的系统全屏入口（v0.2.8）
// 自定义全屏按钮由 DetailView 放在左上角；长按 2×、上滑锁定、锁定后下滑、松手退出（v0.3.1）
final class InlinePlayerVC: AVPlayerViewController, UIGestureRecognizerDelegate {
    weak var session: PlaySession?
    private var speedPress: UILongPressGestureRecognizer?
    private var epSwipe: UIPanGestureRecognizer?
    private var originalRate: Float?
    private var pressStart: CGPoint = .zero
    /// 锁定态已下滑到退出阈值，等待松手后才真正恢复原速
    private var pendingExitBySwipe = false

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
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hideFullScreenControls()
        DispatchQueue.main.async { [weak self] in self?.hideFullScreenControls() }
        if session?.speedLocked == true { session?.speedState = .locked }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 尚未松手就已离开页面：按松手处理待退出状态
        if pendingExitBySwipe { commitExitBySwipe() }
        // 锁定态跨内嵌/全屏保留，只有临时长按才在离开时恢复
        if session?.speedLocked != true { restoreSpeed() }
    }

    private func restoreSpeed() {
        if let r = originalRate { player?.rate = r }
        originalRate = nil
        session?.speedState = .none
    }

    /// 松手后才真正退出 2× 锁定，恢复原来的倍速
    private func commitExitBySwipe() {
        pendingExitBySwipe = false
        session?.speedLocked = false
        if let r = session?.speedOriginalRate { player?.rate = r }
        originalRate = nil
        session?.speedState = .none
    }

    // MARK: - 长按画面 2× 加速，按住上滑锁定，锁定后下滑、松手才退出（红果逻辑 v0.3.1）
    private func setupSpeedPress() {
        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleSpeedPress(_:)))
        lp.minimumPressDuration = 0.25
        // 允许按住上下滑动触发锁定/退出，避免移动超过阈值被系统判为取消
        lp.allowableMovement = 1000
        lp.cancelsTouchesInView = false
        lp.delegate = self
        view.addGestureRecognizer(lp)
        speedPress = lp
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 切集滑动与长按倍速互斥；与系统的点按显示控制条等手势并存
        if (gestureRecognizer === epSwipe && otherGestureRecognizer === speedPress)
            || (gestureRecognizer === speedPress && otherGestureRecognizer === epSwipe) {
            return false
        }
        return true
    }

    /// 快速竖滑才进入切集；长按按住中（pressing/待退出）不抢；锁定 2× 态放行——
    /// 切集时先恢复原速（v0.3.6 修复：锁定态上滑换集被禁导致不生效）
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === epSwipe else { return true }
        if session?.speedState == .pressing || session?.speedState == .pendingExit { return false }
        if let p = gestureRecognizer as? UIPanGestureRecognizer {
            let v = p.velocity(in: view)
            return abs(v.y) > abs(v.x) * 1.2
        }
        return true
    }

    // MARK: - 全屏竖滑切集（对齐红果）：上滑下一集、下滑上一集
    func setupEpisodeSwipe() {
        guard epSwipe == nil else { return }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleEpisodeSwipe(_:)))
        pan.delegate = self
        // 不吞触摸：长按倍速、点按控制条等手势照常工作
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        epSwipe = pan
    }

    @objc private func handleEpisodeSwipe(_ g: UIPanGestureRecognizer) {
        guard g.state == .ended else { return }
        let t = g.translation(in: view)
        let v = g.velocity(in: view)
        // 竖向快速滑动 ≥40pt 且竖向占优、速度足够才判为切集；横向滑动留给系统返回等手势
        guard abs(t.y) >= 40, abs(t.y) > abs(t.x) * 1.2, abs(v.y) > 100 else { return }
        // 锁定 2× 态切集：先恢复原速再换集（v0.3.6）
        if session?.speedLocked == true || session?.speedState != .none {
            commitExitBySwipe()
        }
        session?.onSwipeEpisode?(t.y < 0 ? 1 : -1)
    }

    @objc private func handleSpeedPress(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard let p = player, p.rate > 0 else { return }
            pendingExitBySwipe = false
            pressStart = g.location(in: view)
            if session?.speedLocked == true {
                session?.speedState = .locked
                return
            }
            originalRate = p.rate
            session?.speedOriginalRate = p.rate
            p.rate = 2.0
            session?.speedState = .pressing
        case .changed:
            let loc = g.location(in: view)
            let dy = loc.y - pressStart.y
            let dx = loc.x - pressStart.x
            let isVertical = abs(dy) > abs(dx) * 1.2
            if session?.speedLocked == true {
                // 锁定态下滑：只做「待退出」提示，倍速仍保持 2×，松手才恢复原速
                if dy >= 40 && isVertical {
                    pendingExitBySwipe = true
                    session?.speedState = .pendingExit
                } else if pendingExitBySwipe {
                    // 手指滑回阈值内则取消退出，继续保持锁定 2×
                    pendingExitBySwipe = false
                    session?.speedState = .locked
                }
            } else if dy <= -40 && isVertical {
                // 临时 2× 态上滑锁定倍速，松手不恢复
                session?.speedLocked = true
                originalRate = nil
                player?.rate = 2.0
                session?.speedState = .locked
            } else {
                session?.speedState = .pressing
            }
        case .ended, .cancelled, .failed:
            if pendingExitBySwipe {
                commitExitBySwipe()
                return
            }
            if session?.speedLocked == true {
                session?.speedState = .locked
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
    /// 每秒上报 (当前秒数, 总时长)，用于「继续观看」记住播放进度
    var onTime: ((Double, Double) -> Void)? = nil
    /// 全屏时启用竖滑切集（上滑下一集/下滑上一集）；内嵌小窗不启用
    var allowEpisodeSwipe = false

    final class Coord {
        var lastPaused = false
        var lastURL: URL?
        var lastHeaders: [String: String] = [:]
        var endObserver: NSObjectProtocol?
        var timeObserver: Any?
        var onEnded: ((URL) -> Void)?
        var onProgress: ((Double) -> Void)?
        var onTime: ((Double, Double) -> Void)?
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
            coord.onTime?(time.seconds, dur)
        }
    }

    /// 续播：等 item 就绪后精确 seek 到上次播放秒数，并在 seek 完成后强制起播（v0.3.1）
    /// 旧版在 item 尚未加载 duration 时同步 seek，导致 seek 排队后停在暂停态
    private func applyPendingSeek(session: PlaySession?, player: AVPlayer) {
        guard let s = session, let sec = s.pendingSeek, sec > 1 else { return }
        s.pendingSeek = nil
        s.resumeApplying = true
        let item = player.currentItem
        let rate: Float = (s.speedLocked == true) ? 2.0 : 1.0
        Task { @MainActor in
            var dur: Double = 0
            if let it = item {
                dur = (try? await it.asset.load(.duration).seconds) ?? 0
            }
            guard let it = item, it === player.currentItem else {
                s.resumeApplying = false
                player.playImmediately(atRate: rate)
                return
            }
            let target = (dur.isFinite && dur > 3) ? min(max(sec, 0), dur - 1.5) : max(sec, 0)
            let tm = CMTime(seconds: target, preferredTimescale: 600)
            player.seek(to: tm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak s] _ in
                Task { @MainActor in
                    guard let s = s else { return }
                    s.resumeApplying = false
                    if player.currentItem === it {
                        player.playImmediately(atRate: s.speedLocked ? 2.0 : rate)
                    }
                }
            }
            // 兜底：部分格式 seek completion 迟迟不回时，2.5 秒后强制起播
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak s] in
                guard let s = s, s.resumeApplying else { return }
                s.resumeApplying = false
                player.playImmediately(atRate: rate)
            }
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
        context.coordinator.onTime = onTime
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
        let isResume = (session?.pendingSeek ?? 0) > 1
        applyPendingSeek(session: session, player: player)
        if !isResume, !context.coordinator.lastPaused { player.playImmediately(atRate: session?.speedLocked == true ? 2.0 : 1.0) }
        vc.hideFullScreenControls()
        if allowEpisodeSwipe { vc.setupEpisodeSwipe() }
        return vc
    }

    func updateUIViewController(_ vc: InlinePlayerVC, context: Context) {
        let coord = context.coordinator
        coord.onEnded = onEnded
        coord.onProgress = onProgress
        coord.onTime = onTime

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
                let isResume = (session?.pendingSeek ?? 0) > 1
                applyPendingSeek(session: session, player: p)
                if !isResume { p.playImmediately(atRate: session?.speedLocked == true ? 2.0 : 1.0) }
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
                           onProgress: { session.onProgress?($0) },
                           onTime: { session.onTime?($0, $1) },
                           allowEpisodeSwipe: true)
                    .ignoresSafeArea()
            }

            // 倍速快进提示（SwiftUI 层，全屏长按必定可见，轻透不挡画面）
            SpeedOverlay(session: session)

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
                // 横屏视频（宽>高）进全屏直接横向；刚打开时尺寸可能未就绪，1 秒后补查一次
                if videoIsLandscape { OrientationLock.forceLandscape() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if videoIsLandscape { OrientationLock.forceLandscape() }
                }
            }
        }
        // 全屏里自动衔接/竖滑切集后若换成横屏片源，同样直接转横屏
        .onChange(of: session.seq) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if UserDefaults.standard.object(forKey: "screenFlip") == nil
                    || UserDefaults.standard.bool(forKey: "screenFlip") {
                    if videoIsLandscape { OrientationLock.forceLandscape() }
                }
            }
        }
        .onDisappear {
            OrientationLock.set(allowLandscape: false)
        }
    }

    /// 当前视频是否为横屏（宽>高；尺寸未就绪返回 false）
    private var videoIsLandscape: Bool {
        guard let item = session.player?.currentItem else { return false }
        let s = item.presentationSize
        return s.width > 0 && s.height > 0 && s.width > s.height
    }
}
