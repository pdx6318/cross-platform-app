import SwiftUI
import AVFoundation

/// 预取结果（下一集已解析并缓存解密完成）
private struct PrefetchedEp {
    let media: ResolvedMedia
    let lineIdx: Int
}

// 播放会话：全屏播放器通过它订阅最新片源 / 标题 / 加载提示 / 播完回调
// 根因：fullScreenCover 的内容闭包拿到的是打开全屏那一刻的详情页快照，换集后 @State 变了全屏里也不会刷新，
// 所以 0.2.0 全屏里自动接下一集不生效；改用 ObservableObject 发布后，全屏内实时刷新并 .id 重建播放器。
final class PlaySession: ObservableObject {
    @Published var media: ResolvedMedia?
    @Published var title: String = ""
    /// 全屏顶栏两行展示：剧名 / 当前集
    @Published var filmTitle: String = ""
    @Published var epTitle: String = ""
    @Published var hint: String?
    /// 每成功开播一集 +1：即使两集 URL 相同也强制重建播放器
    @Published var seq: Int = 0
    /// 当前集播完的回调（由 DetailView 注入，入参是播完的那一集 URL）
    var onEnded: ((URL) -> Void)?
    /// 播放进度回调（0~1），用于播到一半时后台预缓存下一集
    var onProgress: ((Double) -> Void)?
    /// 内嵌与全屏共用的播放器：点全屏只换挂载的 VC，绝不暂停、绝不从头播
    var player: AVPlayer?
    /// 长按加速（对齐红果）：长按 2×、上滑锁定、锁定后下滑、松手退出；提示由 SpeedOverlay 绘制
    @Published var speedLocked = false
    @Published var speedState: SpeedHUDState = .none
    var speedOriginalRate: Float = 1.0
    /// 续播：待跳转的秒数（PlayerView 创建/换源后应用一次）
    var pendingSeek: Double? = nil
    /// 续播 seek 进行中（用于 2 秒兜底起播，防止停在暂停）
    var resumeApplying = false
    /// 每秒播放秒数/总时长回调，用于记住续播进度
    var onTime: ((Double, Double) -> Void)?
    /// 全屏竖滑切集（对齐红果）：入参 +1 上滑下一集、-1 下滑上一集
    var onSwipeEpisode: ((Int) -> Void)?
}

// 详情页：对齐安卓版布局——顶部内嵌 16:9 播放器，下方海报信息/导演主演/简介/线路 chips/选集网格
// 线路列表按安卓 filterVideoBeanSource 过滤；全部被过滤时回退展示原始线路（可尝试播放）
struct DetailView: View {
    @StateObject private var favorites = FavoritesStore.shared
    @StateObject private var session = PlaySession()

    // 当前影片（播完自动下一部时会原地切换，所以是状态而非 let）
    @State private var vid: Int
    @State private var vtitle: String
    @State private var vnext: [VodItem]
    @State private var autoPlayPending = false

    @State private var detail: VodDetail?
    @State private var sources: [VodSource] = []
    @State private var error: String?
    @State private var selSource = 0
    @State private var currentPlay: ResolvedMedia?
    @State private var currentEp: Episode?
    @State private var currentEpPos = -1
    @State private var showPlayer = false
    @State private var resolving = false
    @State private var resolveStatus: String?
    @State private var resolveError: String?
    @State private var expandIntro = false
    /// 批量/选集下载
    @State private var downloadPickMode = false
    @State private var pickedEps: Set<String> = []
    @State private var reverseBatch = false
    @State private var batchProgress: String? = nil
    @State private var typeHint: Int? = nil
    /// 半集预取：后台先把下一集解析并缓存解密好，播完即可瞬间衔接（key = Episode.id）
    @State private var prefetched: [String: PrefetchedEp] = [:]
    @State private var prefetchTask: Task<Void, Never>?
    @State private var prefetchKey: String?
    /// 首页「继续观看」带来的续播位置
    @State private var resumeEpName: String?
    @State private var resumeSeconds: Double = 0
    /// 待应用到下一次开播的续播秒数
    @State private var pendingSeek: Double = 0
    @State private var lastProgressSave: Date = .distantPast

    /// - listNext：从分类列表页进入时带上的「当前影片之后的列表」，用于「播完后播放下一部」
    /// - typeId：栏目 id 提示（详情页 /detail 也带 type_id，这里作为兜底）
    /// - resumeEpName / resumeSeconds：从观看历史进入时直接跳到原集原进度
    init(vodId: Int, title: String, listNext: [VodItem] = [], typeId: Int? = nil,
         resumeEpName: String? = nil, resumeSeconds: Double = 0) {
        _vid = State(initialValue: vodId)
        _vtitle = State(initialValue: title)
        _vnext = State(initialValue: listNext)
        _typeHint = State(initialValue: typeId)
        _resumeEpName = State(initialValue: resumeEpName)
        _resumeSeconds = State(initialValue: resumeSeconds)
        // 关键：从「继续观看/观看历史」进入时打开自动起播开关，否则 load() 后只显示详情不播放
        let wantsResume = resumeSeconds > 1 || !(Txt.clean(resumeEpName ?? "").isEmpty)
        _autoPlayPending = State(initialValue: wantsResume)
    }

    private var showTitle: String {
        let n = Txt.clean(detail?.vodName)
        return n.isEmpty ? Txt.clean(vtitle) : n
    }

    /// 全屏播放器顶栏标题：影片名 · 当前集
    private var fullTitle: String {
        let ep = Txt.clean(currentEp?.name ?? "")
        return ep.isEmpty ? showTitle : "\(showTitle) · \(ep)"
    }

    var body: some View {
        Group {
            if let d = detail {
                // 播放器固定在页面顶部不随滚动（对齐红果）：下滑看简介/选集时画面持续可见
                VStack(spacing: 0) {
                    playerArea(d)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            // 海报 + 信息（安卓版样式）
                        HStack(alignment: .top, spacing: 12) {
                            PosterImage(urlString: d.vodPic, placeholderText: showTitle)
                                .frame(width: 110, height: 154)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(showTitle)
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.primary)
                                if let s = d.vodScore, !s.isEmpty {
                                    Text("★ \(s)").foregroundColor(.orange)
                                }
                                Text([d.vodYear, d.vodArea, d.vodClass].compactMap { Txt.clean($0) }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                                if let r = d.vodRemarks, !r.isEmpty {
                                    Text(Txt.clean(r)).font(.system(size: 12)).foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal)

                        // 导演 / 主演（对齐安卓详情）
                        if let dir = d.vodDirector, !dir.isEmpty {
                            Text("导演：\(Txt.clean(dir))")
                                .font(.system(size: 12)).foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.horizontal)
                        }
                        if let act = d.vodActor, !act.isEmpty {
                            Text("主演：\(Txt.clean(act))")
                                .font(.system(size: 12)).foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.horizontal)
                        }

                        // 简介（点击展开/收起）
                        if let c = d.vodContent, !c.isEmpty {
                            let plain = Txt.clean(c).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                            Text(plain)
                                .font(.system(size: 13)).foregroundColor(.secondary)
                                .lineLimit(expandIntro ? nil : 3)
                                .padding(.horizontal)
                                .onTapGesture { expandIntro.toggle() }
                        }

                            sourceBlock
                        }
                        .padding(.top, 12)
                        .padding(.bottom)
                    }
                }
            } else if let e = error {
                VStack(spacing: 12) {
                    Text(e).foregroundColor(.secondary)
                    Button("重试") { load() }.buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
            }
        }
        // 全屏沉浸播放：全屏视图订阅 session，换集/加载提示/标题实时刷新
        .fullScreenCover(isPresented: $showPlayer) {
            FullScreenPlayer(session: session)
        }
        .overlay {
            if resolving {
                VStack(spacing: 8) {
                    ProgressView()
                    if let s = batchProgress ?? resolveStatus {
                        Text(s).font(.system(size: 12)).foregroundColor(.secondary)
                    }
                }
                .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .overlay {
            if let msg = resolveError {
                Text(msg)
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { resolveError = nil }
                    }
            }
        }
        .navigationTitle(showTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    favorites.toggle(vodId: vid,
                                     title: showTitle,
                                     pic: detail?.vodPic,
                                     remarks: detail?.vodRemarks)
                } label: {
                    Image(systemName: favorites.isFavorite(vid) ? "star.fill" : "star")
                        .foregroundColor(favorites.isFavorite(vid) ? .yellow : .secondary)
                }
            }
        }
        .onAppear {
            // 播完回调统一走这里（内嵌/全屏都调它）；只接受「当前正在播的那一集」的结束事件
            session.onEnded = { endedURL in playNext(from: endedURL) }
            session.onProgress = { maybePrefetchNext(progress: $0) }
            session.onTime = { sec, dur in saveProgress(seconds: sec, duration: dur) }
            session.onSwipeEpisode = { delta in swipeEpisode(delta) }
            if detail == nil && error == nil { load() }
        }
        // 退出详情页兜底：暂停全部播放器（全屏播放打开时本回调也会触发，此时 showPlayer==true 跳过）
        .onDisappear {
            if !showPlayer {
                saveProgress(seconds: session.player?.currentTime().seconds ?? 0,
                             duration: session.player?.currentItem?.duration.seconds ?? 0,
                             force: true)
                PlayerRegistry.shared.pauseAll()
                resetPrefetch()
                session.onEnded = nil
                session.onProgress = nil
                session.onTime = nil
                session.onSwipeEpisode = nil
            }
        }
    }

    // MARK: - 顶部播放区（未播放：封面+播放按钮；播放中：内嵌播放器+全屏按钮）

    @ViewBuilder private func playerArea(_ d: VodDetail) -> some View {
        let h = UIScreen.main.bounds.width * 9.0 / 16.0
        if let cp = currentPlay {
            ZStack(alignment: .topLeading) {
                Color.black
                // 内嵌与全屏共享 session.player：点全屏只切换挂载 VC，播放不暂停、不重播
                // 换集走 replaceCurrentItem 原地换源，全屏播放不中断
                PlayerView(url: cp.url, headers: cp.headers,
                           session: session, active: !showPlayer,
                           onEnded: { playNext(from: $0) },
                           onProgress: { if !showPlayer { maybePrefetchNext(progress: $0) } },
                           onTime: { session.onTime?($0, $1) })
                // 倍速快进提示（SwiftUI 层，内嵌/全屏都能显示，不挡画面）
                SpeedOverlay(session: session, compact: true)
                VStack {
                    HStack(spacing: 0) {
                        // 左上角自定义全屏按钮：位置与 44×44 点击区对齐原系统全屏按钮
                        Button {
                            // 打开全屏前同步剧名/集数/提示（全屏内读 session）
                            session.title = fullTitle
                            session.filmTitle = showTitle
                            session.epTitle = Txt.clean(currentEp?.name ?? "")
                            session.hint = resolving ? (resolveStatus ?? "正在加载…") : nil
                            showPlayer = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 20, weight: .regular))
                                .foregroundColor(.white)
                                .frame(width: 44, height: 44)
                                .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        Spacer()
                        if let ep = currentEp {
                            Button {
                                download(ep)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundColor(.white)
                                    .frame(width: 44, height: 44)
                                    .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }
                        }
                    }
                    .padding(EdgeInsets(top: 2, leading: 2, bottom: 0, trailing: 8))
                    Spacer()
                }
            }
            .frame(height: h)
        } else {
            ZStack {
                PosterImage(urlString: d.vodPic, placeholderText: showTitle)
                    .scaledToFill()
                Color.black.opacity(0.4)
                Button {
                    playFirst()
                } label: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 54))
                        .foregroundColor(.white)
                        .shadow(radius: 6)
                }
            }
            .frame(height: h)
            .clipped()
        }
    }

    // MARK: - 线路 + 选集

    @ViewBuilder private var sourceBlock: some View {
        if sources.isEmpty {
            Text("该影片暂无可选播放线路")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else {
            // 当前播放提示条
            if let ep = currentEp, selSource >= 0, selSource < sources.count {
                Text("正在播放：\(Txt.clean(ep.name).isEmpty ? "正片" : Txt.clean(ep.name))  ·  \(lineName(sources[selSource]))")
                    .font(.system(size: 12))
                    .foregroundColor(.red)
                    .padding(.horizontal)
            }

            // 线路选择（安卓版 chips，显示服务端线路名）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(sources.indices, id: \.self) { i in
                        let src = sources[i]
                        Button {
                            selSource = i
                        } label: {
                            Text(lineName(src))
                                .font(.system(size: 13, weight: selSource == i ? .bold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(selSource == i ? Color.red : Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 14))
                                .foregroundColor(selSource == i ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }

            // 选集网格（多集时提供「全部下载 / 选集下载」，对齐牛牛的批量下载体验）
            if selSource >= 0, selSource < sources.count, let eps = sources[selSource].episodes {
                if eps.count > 1 {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                downloadBatch(eps)
                            } label: {
                                Label("全部下载(\(eps.count)集)", systemImage: "arrow.down.to.line")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Color.red, in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundColor(.white)
                            }
                            .buttonStyle(.plain)
                            Button {
                                withAnimation {
                                    downloadPickMode.toggle()
                                    if !downloadPickMode { pickedEps.removeAll() }
                                }
                            } label: {
                                Text(downloadPickMode ? "退出选集" : "选集下载")
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundColor(.primary)
                            }
                            .buttonStyle(.plain)
                            if downloadPickMode {
                                Button {
                                    reverseBatch.toggle()
                                } label: {
                                    Text(reverseBatch ? "正序" : "倒序")
                                        .font(.system(size: 12)).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button { pickedEps = Set(eps.map { $0.id }) } label: {
                                    Text("全选").font(.system(size: 12)).foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                                Button { pickedEps.removeAll() } label: {
                                    Text("清空").font(.system(size: 12)).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Spacer()
                            }
                        }
                        if downloadPickMode {
                            HStack {
                                Text("已选 \(pickedEps.count) 集")
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                                Spacer()
                                Button {
                                    downloadBatch(orderedPicked(from: eps))
                                } label: {
                                    Text("下载选中(\(pickedEps.count))")
                                        .font(.system(size: 12, weight: .semibold))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .background(pickedEps.isEmpty ? Color.gray : Color.red,
                                                    in: RoundedRectangle(cornerRadius: 8))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(.plain)
                                .disabled(pickedEps.isEmpty || resolving)
                            }
                        }
                    }
                    .padding(.horizontal)
                }

                let cols = [GridItem(.adaptive(minimum: 90), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(eps) { ep in
                        let picked = downloadPickMode && pickedEps.contains(ep.id)
                        Button {
                            if downloadPickMode {
                                if picked { pickedEps.remove(ep.id) } else { pickedEps.insert(ep.id) }
                            } else {
                                play(ep)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                if downloadPickMode {
                                    Image(systemName: picked ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 12))
                                        .foregroundColor(picked ? .white : .secondary)
                                }
                                Text(Txt.clean(ep.name).isEmpty ? "播放" : Txt.clean(ep.name))
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(picked ? Color.red : Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .foregroundColor(picked ? .white : (currentEp?.id == ep.id ? Color.red : .primary))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func lineName(_ src: VodSource) -> String {
        let pid = src.playerId ?? ""
        let name = Txt.clean(PlayResolver.displayName(pid))
        return name.isEmpty ? "线路\(sources.firstIndex(where: { $0.id == src.id }).map { $0 + 1 } ?? 1)" : name
    }

    /// 解析状态同步到全屏提示（全屏里换集时显示「正在解析线路…」「正在缓存解密…」）
    /// silent=true 用于后台预取下一集，不干扰当前播放的提示
    private func updateStatus(_ s: String?, silent: Bool = false) {
        if silent { return }
        resolveStatus = s
        session.hint = s
    }

    private func playFirst() {
        guard let first = sources.first?.episodes?.first else {
            resolveError = "该影片暂无可播放的选集"
            return
        }
        play(first)
    }

    /// 从观看历史进入：按记忆的集名定位（优先当前线路，其次全部线路），并带上原播放秒数
    private func playInitial() {
        let clean = Txt.clean(resumeEpName ?? "")
        if !clean.isEmpty {
            func findEp(_ eps: [Episode], exact: Bool) -> Episode? {
                eps.first { e in
                    let n = Txt.clean(e.name)
                    if exact { return n == clean }
                    return !n.isEmpty && (n.contains(clean) || clean.contains(n))
                }
            }
            var hit: (Int, Episode)?
            if selSource >= 0, selSource < sources.count, let eps = sources[selSource].episodes {
                if let e = findEp(eps, exact: true) ?? findEp(eps, exact: false) {
                    hit = (selSource, e)
                }
            }
            if hit == nil {
                for (i, src) in sources.enumerated() {
                    guard let eps = src.episodes else { continue }
                    if let e = findEp(eps, exact: true) ?? findEp(eps, exact: false) {
                        hit = (i, e)
                        break
                    }
                }
            }
            if let (lineIdx, ep) = hit {
                selSource = lineIdx
                pendingSeek = resumeSeconds
                resumeSeconds = 0
                play(ep)
                return
            }
        }
        playFirst()
    }

    /// 记住当前播放秒数（节流 3 秒写一次；换集/退出时强制写）
    private func saveProgress(seconds: Double, duration: Double, force: Bool = false) {
        guard seconds > 0, duration > 2, seconds < duration - 2, let ep = currentEp else { return }
        if !force, Date().timeIntervalSince(lastProgressSave) < 3 { return }
        lastProgressSave = Date()
        HistoryStore.shared.updateProgress(vodId: vid, epName: Txt.clean(ep.name),
                                           seconds: seconds, duration: duration)
    }

    private func play(_ ep: Episode) {
        guard !resolving, !sources.isEmpty, let raw = ep.url else { return }
        // 切集前先落盘上一集进度
        if currentEp != nil {
            saveProgress(seconds: session.player?.currentTime().seconds ?? 0,
                         duration: session.player?.currentItem?.duration.seconds ?? 0,
                         force: true)
        }
        // 仅允许 Wi-Fi 播放：限制新发起的网络播放，本地视频不受影响
        if UserDefaults.standard.bool(forKey: "wifiPlay") && NetCheck.isExpensive() {
            resolveError = "当前为蜂窝网络，已开启「仅允许 Wi-Fi 播放」"
            return
        }
        let startIdx = selSource
        // 记录这一集在「当前线路选集列表」里的位置（换线路解析后仍按同一位置取下一集）
        let pos = (startIdx >= 0 && startIdx < sources.count)
            ? (sources[startIdx].episodes?.firstIndex(where: { $0.id == ep.id }) ?? -1)
            : -1
        // 半集预取命中：直接复用已解析并缓存解密好的片源，零等待无缝接下一集
        if let hit = prefetched.removeValue(forKey: ep.id), hit.lineIdx == startIdx {
            applyPlayed(ep: ep, pos: pos, media: hit.media, okIdx: hit.lineIdx)
            return
        }
        resolving = true
        // 后台正在预取的就是这一集：等它完成直接复用，避免同一集重复解析下载（v0.3.7）
        if prefetchKey == ep.id, prefetchTask != nil {
            updateStatus("正在缓冲下一集…")
            Task { @MainActor in
                let waitStart = Date()
                while !Task.isCancelled, self.prefetchTask != nil,
                      Date().timeIntervalSince(waitStart) < 120 {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    if let hit = self.prefetched[ep.id], hit.lineIdx == startIdx {
                        self.prefetched.removeValue(forKey: ep.id)
                        self.resolving = false
                        self.updateStatus(nil)
                        self.applyPlayed(ep: ep, pos: pos, media: hit.media, okIdx: hit.lineIdx)
                        return
                    }
                }
                // 预取结束但没缓存成功（失败/换线路）：回到正常解析流程
                self.resolving = false
                self.play(ep)
            }
            return
        }
        updateStatus("正在解析线路…")
        Task { @MainActor in
            defer {
                resolving = false
                updateStatus(nil)
            }
            do {
                let (media, okIdx) = try await resolveBest(ep: ep, startIdx: startIdx, decrypt: true)
                applyPlayed(ep: ep, pos: pos, media: media, okIdx: okIdx)
            } catch {
                resolveError = Txt.clean((error as? APIError)?.message ?? "线路解析失败，请换一条线路")
                if showPlayer { showPlayer = false }
            }
        }
    }

    /// 开播落盘：统一更新内嵌与全屏播放会话、历史与线路记忆
    private func applyPlayed(ep: Episode, pos: Int, media: ResolvedMedia, okIdx: Int) {
        currentEp = ep
        currentEpPos = pos
        currentPlay = media
        selSource = okIdx
        session.seq += 1
        session.media = media
        let epName = Txt.clean(ep.name)
        session.title = epName.isEmpty ? showTitle : "\(showTitle) · \(epName)"
        session.filmTitle = showTitle
        session.epTitle = epName
        session.hint = nil
        // 续播秒数交给 PlayerView 在新 item 上应用一次
        let resumeSec = pendingSeek
        session.pendingSeek = resumeSec > 1 ? resumeSec : nil
        pendingSeek = 0
        // 注意：不强制关全屏——全屏看到结尾自动衔接下一集时保持全屏，只换播放源
        HistoryStore.shared.record(vodId: vid,
                                   title: showTitle,
                                   pic: detail?.vodPic,
                                   lineName: lineName(sources[selSource]),
                                   epName: epName)
        if resumeSec > 1 {
            HistoryStore.shared.restoreProgress(vodId: vid, epName: epName, seconds: resumeSec)
        }
        if UserDefaults.standard.object(forKey: "rememberLastLine") == nil
            || UserDefaults.standard.bool(forKey: "rememberLastLine") {
            UserDefaults.standard.set(sources[selSource].playerId ?? "", forKey: "lastLine_\(vid)")
        }
    }

    /// 播到 1/4 就后台预取并缓存解密下一集，预取完自动续取下下集（连续预缓存，对齐红果）；
    /// 不弹提示、不改当前线路、不打断当前播放。缓存上限 2 集，超出时清掉最早缓的
    private func maybePrefetchNext(progress: Double) {
        guard progress >= 0.25, !resolving, prefetchTask == nil,
              selSource >= 0, selSource < sources.count,
              let eps = sources[selSource].episodes, eps.count > 1 else { return }
        var pos = currentEpPos
        if pos < 0 || pos >= eps.count {
            pos = currentEp.flatMap { ce in eps.firstIndex(where: { $0.id == ce.id }) } ?? -1
        }
        guard pos >= 0 else { return }
        // 预取目标：下一集；若下一集已缓存则尝试下下集（连续预缓存）
        var target = pos + 1
        if target >= eps.count { return }
        if prefetched[eps[target].id] != nil {
            target += 1
            guard target < eps.count, eps[target].url != nil else { return }
        }
        let next = eps[target]
        guard next.url != nil, prefetched[next.id] == nil, prefetchKey != next.id else { return }
        // 缓存上限 2 集：清掉早已播过/位置靠前的旧缓存，控制磁盘与内存
        if prefetched.count >= 2 {
            let keep = Set([eps[pos].id, eps[pos + 1].id, next.id])
            for k in prefetched.keys where !keep.contains(k) { prefetched.removeValue(forKey: k) }
        }
        prefetchKey = next.id
        let wantVod = vid
        let lineIdx = selSource
        prefetchTask = Task { @MainActor in
            defer { prefetchTask = nil }
            do {
                let (media, okIdx) = try await resolveBest(ep: next, startIdx: lineIdx,
                                                           decrypt: true, silent: true)
                guard !Task.isCancelled, wantVod == self.vid else { return }
                prefetched[next.id] = PrefetchedEp(media: media, lineIdx: okIdx)
            } catch {
                // 预取失败不打扰当前播放；到结尾时仍走正常解析/换线路流程
            }
        }
    }

    private func resetPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetched.removeAll()
        prefetchKey = nil
    }

    /// 按线路顺序解析（当前线路优先），失败自动切换下一条
    /// - decrypt=true：播放场景，keymp4 加密流先缓存解密再返回本地文件
    /// - decrypt=false：下载场景，返回原始解析结果（含密钥），由 DownloadManager 下载并解密
    private func resolveBest(ep: Episode, startIdx: Int, decrypt: Bool, silent: Bool = false) async throws -> (ResolvedMedia, Int) {
        guard let curRaw = ep.url, startIdx >= 0, startIdx < sources.count else {
            throw APIError(message: "该影片暂无可播放的选集")
        }
        var candidates: [(idx: Int, pid: String, raw: String)] = []
        candidates.append((startIdx, sources[startIdx].playerId ?? "", curRaw))
        if let idx = sources[startIdx].episodes?.firstIndex(where: { $0.id == ep.id }) {
            for i in 0..<sources.count where i != startIdx {
                if let eps = sources[i].episodes, idx < eps.count, let u = eps[idx].url {
                    candidates.append((i, sources[i].playerId ?? "", u))
                }
            }
        }
        var lastError: Error = APIError(message: "线路解析失败，请换一条线路")
        let startedAt = Date()
        for (n, cand) in candidates.enumerated() {
            if n > 0 {
                // 总耗时兜底：避免线路多时逐条死等
                if Date().timeIntervalSince(startedAt) > 35 { break }
                updateStatus("线路不可用，自动切换到第 \(n + 1) 条线路…", silent: silent)
            }
            let media: ResolvedMedia
            do {
                media = try await PlayResolver.resolve(playerId: cand.pid, raw: cand.raw)
            } catch {
                lastError = error
                continue
            }
            guard decrypt, let k = media.keymp4Key, !k.isEmpty else {
                return (media, cand.idx)
            }
            updateStatus("正在缓存解密，请稍候…", silent: silent)
            do {
                let local = try await StreamCache.shared.prepare(
                    url: media.url, headers: media.headers, keyHex: k,
                    vodId: vid,
                    epName: Txt.clean(ep.name).isEmpty ? "正片" : Txt.clean(ep.name),
                    onProgress: { _ in })
                return (ResolvedMedia(url: local, headers: [:], keymp4Key: nil), cand.idx)
            } catch {
                let msg = (error as? APIError)?.message ?? "格式不支持"
                lastError = APIError(message: "片源解密失败：\(msg)，请换一条线路")
                continue
            }
        }
        throw lastError
    }

    /// 播完自动无缝衔接下一集（当前线路顺序下一集）；已是最后一集则尝试「播完后播放下一部」
    /// 全屏竖滑切集（对齐红果）：delta +1 上滑下一集、-1 下滑上一集；边界时给轻提示
    private func swipeEpisode(_ delta: Int) {
        guard !resolving else { return }
        guard selSource >= 0, selSource < sources.count,
              let eps = sources[selSource].episodes, !eps.isEmpty else { return }
        var pos = currentEpPos
        if pos < 0 || pos >= eps.count {
            pos = currentEp.flatMap { ce in eps.firstIndex(where: { $0.id == ce.id }) } ?? -1
        }
        let np = pos + delta
        guard np >= 0, np < eps.count else {
            let msg = delta > 0 ? "已经是最后一集了" : "已经是第一集了"
            session.hint = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak session] in
                if session?.hint == msg { session?.hint = nil }
            }
            return
        }
        // 上滑下一集优先命中半集预取缓存，无缝衔接
        play(eps[np])
    }

    private func playNext(from endedURL: URL) {
        // 只认当前正在播的这一集：内嵌 + 全屏两个播放器都可能上报结束事件，避免重复推进连跳两集
        guard !resolving, let cur = currentPlay, cur.url == endedURL else { return }
        guard selSource >= 0, selSource < sources.count,
              let eps = sources[selSource].episodes, !eps.isEmpty else {
            nextFilmIfNeeded()
            return
        }
        var pos = currentEpPos
        if pos < 0 || pos >= eps.count {
            pos = currentEp.flatMap { ce in eps.firstIndex(where: { $0.id == ce.id }) } ?? -1
        }
        if pos >= 0, pos + 1 < eps.count {
            play(eps[pos + 1])
        } else {
            // 最后一集播完
            nextFilmIfNeeded()
        }
    }

    /// 「播完后播放下一部」：仅当开启该开关且从分类列表进入时生效，按列表顺序播下一部（从第 1 集开始）
    private func nextFilmIfNeeded() {
        guard UserDefaults.standard.bool(forKey: "autoNextFilm"),
              let nxt = vnext.first, nxt.vodId != vid else { return }
        // 退出全屏，原地切到下一部详情并自动播第 1 集
        switchToFilm(nxt)
    }

    private func switchToFilm(_ item: VodItem) {
        showPlayer = false
        resetPrefetch()
        vid = item.vodId
        vtitle = item.vodName ?? ""
        if let at = vnext.firstIndex(where: { $0.vodId == item.vodId }) {
            vnext = Array(vnext[(at + 1)...])
        }
        detail = nil
        sources = []
        error = nil
        selSource = 0
        currentPlay = nil
        currentEp = nil
        currentEpPos = -1
        session.media = nil
        session.title = vtitle
        session.filmTitle = vtitle
        session.epTitle = ""
        session.hint = nil
        session.pendingSeek = nil
        session.speedLocked = false
        session.speedState = .none
        session.player?.rate = session.speedOriginalRate
        resumeEpName = nil
        resumeSeconds = 0
        resolveError = nil
        expandIntro = false
        autoPlayPending = true
        load()
    }

    /// 下载当前选集：直链(mp4)直接下载；m3u8 走 HLS 离线缓存；keymp4 加密流下载后自动解密
    private func download(_ ep: Episode) {
        guard !resolving, !sources.isEmpty, let raw = ep.url else { return }
        resolving = true
        resolveStatus = nil
        let startIdx = selSource
        let tid = detail?.typeId ?? typeHint
        let pic = detail?.vodPic
        Task { @MainActor in
            defer { resolving = false }
            do {
                // 下载场景返回原始解析结果（keymp4 带密钥），由 DownloadManager 下载到本地再解密
                let (media, okIdx) = try await resolveBest(ep: ep, startIdx: startIdx, decrypt: false)
                selSource = okIdx
                if let reason = DownloadManager.shared.start(vodId: vid, title: showTitle,
                                                             epName: Txt.clean(ep.name).isEmpty ? "正片" : Txt.clean(ep.name),
                                                             url: media.url, headers: media.headers,
                                                             cryptKey: media.keymp4Key,
                                                             typeId: tid, pic: pic) {
                    resolveError = Txt.clean(reason)
                } else {
                    resolveError = "已开始下载，可在「我的-我的下载」查看进度"
                }
            } catch {
                resolveError = Txt.clean((error as? APIError)?.message ?? "线路解析失败，无法下载")
            }
        }
    }

    /// 批量下载（全部下载 / 选集下载）：串行解析加入队列，最多 3 个并发下载
    private func downloadBatch(_ eps: [Episode]) {
        guard !resolving, !sources.isEmpty, !eps.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: "wifiOnlyDownload") && NetCheck.isExpensive() {
            resolveError = "当前为蜂窝网络，已开启「仅允许 Wi-Fi 下载」（可在 设置-播放下载 关闭）"
            return
        }
        let ordered = reverseBatch ? Array(eps.reversed()) : eps
        let startIdx = selSource
        let tid = detail?.typeId ?? typeHint
        let pic = detail?.vodPic
        resolving = true
        batchProgress = "正在准备批量下载…"
        Task { @MainActor in
            defer {
                resolving = false
                batchProgress = nil
                downloadPickMode = false
                pickedEps.removeAll()
            }
            var ok = 0
            var consecutiveFail = 0
            let started = Date()
            for (i, ep) in ordered.enumerated() {
                guard ep.url != nil else { continue }
                if Date().timeIntervalSince(started) > 240 { break }
                batchProgress = "正在添加第 \(i + 1)/\(ordered.count) 集…"
                do {
                    let (media, _) = try await resolveBest(ep: ep, startIdx: startIdx, decrypt: false)
                    let epName = Txt.clean(ep.name).isEmpty ? "正片" : Txt.clean(ep.name)
                    if let reason = DownloadManager.shared.start(
                        vodId: vid, title: showTitle, epName: epName,
                        url: media.url, headers: media.headers, cryptKey: media.keymp4Key,
                        typeId: tid, pic: pic) {
                        resolveError = Txt.clean(reason)
                        break
                    }
                    ok += 1
                    consecutiveFail = 0
                } catch {
                    consecutiveFail += 1
                    // 连续 3 集解析不出片源，基本可判定当前线路这批集无源，及时停手
                    if consecutiveFail >= 3 { break }
                }
            }
            resolveError = ok > 0
                ? "已添加 \(ok)/\(ordered.count) 集到下载队列，可在「我的-我的下载」查看"
                : "选集解析失败，请换一条线路重试"
        }
    }

    private func orderedPicked(from eps: [Episode]) -> [Episode] {
        let chosen = eps.filter { pickedEps.contains($0.id) }
        return reverseBatch ? Array(chosen.reversed()) : chosen
    }

    private func load() {
        error = nil
        let wantId = vid
        Task { @MainActor in
            do {
                let d = try await APIClient.shared.get(VodDetail.self, path: "detail", query: ["vod_id": String(wantId)])
                // 已切换到另一部影片时丢弃旧响应
                guard wantId == vid else { return }
                detail = d
                let filtered = await PlayResolver.filterSources(d.sources)
                guard wantId == vid else { return }
                // 全部线路被过滤时回退展示原始线路（让用户仍可尝试）
                sources = filtered.isEmpty ? (d.sources ?? []) : filtered
                // 恢复上次选择的线路
                if let last = UserDefaults.standard.string(forKey: "lastLine_\(wantId)"),
                   let idx = sources.firstIndex(where: { $0.playerId == last }) {
                    selSource = idx
                } else {
                    selSource = 0
                }
                // 自动播放：从观看历史进入时跳回原集原进度，否则播第 1 集
                if autoPlayPending {
                    autoPlayPending = false
                    playInitial()
                }
            } catch {
                guard wantId == vid else { return }
                self.error = Txt.clean(error.localizedDescription)
            }
        }
    }
}
