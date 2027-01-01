import SwiftUI

// 详情页：对齐安卓版布局——顶部内嵌 16:9 播放器，下方海报信息/导演主演/简介/线路 chips/选集网格
// 线路列表按安卓 filterVideoBeanSource 过滤；全部被过滤时回退展示原始线路（可尝试播放）
struct DetailView: View {
    let vodId: Int
    let title: String
    @StateObject private var favorites = FavoritesStore.shared

    @State private var detail: VodDetail?
    @State private var sources: [VodSource] = []
    @State private var error: String?
    @State private var selSource = 0
    @State private var currentPlay: (url: URL, headers: [String: String])?
    @State private var currentEp: Episode?
    @State private var showPlayer = false
    @State private var resolving = false
    @State private var resolveError: String?
    @State private var expandIntro = false

    private var showTitle: String {
        let n = Txt.clean(detail?.vodName)
        return n.isEmpty ? Txt.clean(title) : n
    }

    var body: some View {
        Group {
            if let d = detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        playerArea(d)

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
                    .padding(.bottom)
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
        // 点击内嵌播放器右上角按钮进入全屏沉浸播放
        .fullScreenCover(isPresented: $showPlayer) {
            if let cp = currentPlay {
                FullScreenPlayer(title: showTitle, url: cp.url, headers: cp.headers,
                                 onEnded: { playNext() })
            }
        }
        .overlay {
            if resolving { ProgressView("线路解析中…").padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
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
                    favorites.toggle(vodId: vodId,
                                     title: showTitle,
                                     pic: detail?.vodPic,
                                     remarks: detail?.vodRemarks)
                } label: {
                    Image(systemName: favorites.isFavorite(vodId) ? "star.fill" : "star")
                        .foregroundColor(favorites.isFavorite(vodId) ? .yellow : .secondary)
                }
            }
        }
        .onAppear { if detail == nil { load() } }
        // 退出详情页兜底：暂停全部播放器（全屏播放打开时本回调也会触发，此时 showPlayer==true 跳过）
        .onDisappear {
            if !showPlayer { PlayerRegistry.shared.pauseAll() }
        }
    }

    // MARK: - 顶部播放区（未播放：封面+播放按钮；播放中：内嵌播放器+全屏按钮）

    @ViewBuilder private func playerArea(_ d: VodDetail) -> some View {
        let h = UIScreen.main.bounds.width * 9.0 / 16.0
        if let cp = currentPlay {
            ZStack(alignment: .topTrailing) {
                Color.black
                PlayerView(url: cp.url, headers: cp.headers, paused: showPlayer)
                    .id(cp.url.absoluteString)
                VStack(spacing: 8) {
                    Button {
                        showPlayer = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .frame(width: 30, height: 30)
                            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    }
                    if let ep = currentEp {
                        Button {
                            download(ep)
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white.opacity(0.9))
                                .frame(width: 30, height: 30)
                                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(8)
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
            if let ep = currentEp {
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

            // 选集网格（安卓版同款自适应网格）
            if let eps = sources[selSource].episodes {
                let cols = [GridItem(.adaptive(minimum: 90), spacing: 8)]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(eps) { ep in
                        Button {
                            play(ep)
                        } label: {
                            Text(Txt.clean(ep.name).isEmpty ? "播放" : Txt.clean(ep.name))
                                .font(.system(size: 13))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                                .foregroundColor(currentEp?.id == ep.id ? Color.red : .primary)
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

    private func playFirst() {
        guard let first = sources.first?.episodes?.first else {
            resolveError = "该影片暂无可播放的选集"
            return
        }
        play(first)
    }

    private func play(_ ep: Episode) {
        guard !resolving, selSource < sources.count, let raw = ep.url else { return }
        // 仅允许 Wi-Fi 播放：限制新发起的网络播放，本地视频不受影响
        if UserDefaults.standard.bool(forKey: "wifiPlay") && NetCheck.isExpensive() {
            resolveError = "当前为蜂窝网络，已开启「仅允许 Wi-Fi 播放」"
            return
        }
        resolving = true
        let pid = sources[selSource].playerId ?? ""
        Task {
            defer { resolving = false }
            do {
                let (u, hs) = try await PlayResolver.resolve(playerId: pid, raw: raw)
                currentEp = ep
                currentPlay = (u, hs)
                showPlayer = false
                // 记录观看历史
                HistoryStore.shared.record(vodId: vodId,
                                           title: showTitle,
                                           pic: detail?.vodPic,
                                           lineName: lineName(sources[selSource]),
                                           epName: Txt.clean(ep.name))
                // 记住上次选择的线路（默认开启）
                if UserDefaults.standard.object(forKey: "rememberLastLine") == nil
                    || UserDefaults.standard.bool(forKey: "rememberLastLine") {
                    UserDefaults.standard.set(pid, forKey: "lastLine_\(vodId)")
                }
            } catch {
                resolveError = Txt.clean((error as? APIError)?.message ?? "线路解析失败，请换一条线路")
            }
        }
    }

    /// 播完自动播放下一集（「播完后播放下一部」开关控制）
    private func playNext() {
        guard UserDefaults.standard.bool(forKey: "autoNextFilm"),
              selSource < sources.count,
              let eps = sources[selSource].episodes,
              let cur = currentEp,
              let idx = eps.firstIndex(where: { $0.id == cur.id }),
              idx + 1 < eps.count else { return }
        play(eps[idx + 1])
    }

    /// 下载当前选集：直链(mp4)直接下载；m3u8 走 HLS 离线缓存（与安卓版下载对等）
    private func download(_ ep: Episode) {
        guard !resolving, selSource < sources.count, let raw = ep.url else { return }
        resolving = true
        let pid = sources[selSource].playerId ?? ""
        Task {
            defer { resolving = false }
            do {
                let (u, hs) = try await PlayResolver.resolve(playerId: pid, raw: raw)
                if let reason = DownloadManager.shared.start(vodId: vodId, title: showTitle,
                                                             epName: Txt.clean(ep.name).isEmpty ? "正片" : Txt.clean(ep.name),
                                                             url: u, headers: hs) {
                    resolveError = Txt.clean(reason)
                } else {
                    resolveError = "已开始下载，可在「我的-我的下载」查看进度"
                }
            } catch {
                resolveError = Txt.clean((error as? APIError)?.message ?? "线路解析失败，无法下载")
            }
        }
    }

    private func load() {
        error = nil
        Task {
            do {
                let d = try await APIClient.shared.get(VodDetail.self, path: "detail", query: ["vod_id": String(vodId)])
                detail = d
                let filtered = await PlayResolver.filterSources(d.sources)
                // 全部线路被过滤时回退展示原始线路（让用户仍可尝试）
                sources = filtered.isEmpty ? (d.sources ?? []) : filtered
                // 恢复上次选择的线路
                if let last = UserDefaults.standard.string(forKey: "lastLine_\(vodId)"),
                   let idx = sources.firstIndex(where: { $0.playerId == last }) {
                    selSource = idx
                } else {
                    selSource = 0
                }
            } catch {
                self.error = Txt.clean(error.localizedDescription)
            }
        }
    }
}
