import SwiftUI

// 详情页：对齐安卓版（海报+信息、导演/主演、简介、线路 chips、选集网格、全屏播放）
// 线路列表按安卓 filterVideoBeanSource 规则过滤（enable=0 的死线路不展示）
struct DetailView: View {
    let vodId: Int
    let title: String

    @State private var detail: VodDetail?
    @State private var sources: [VodSource] = []
    @State private var error: String?
    @State private var selSource = 0
    @State private var playerURL: URL?
    @State private var playerHeaders: [String: String] = [:]
    @State private var showPlayer = false
    @State private var resolving: Episode?
    @State private var resolveError: String?
    @State private var expandIntro = false

    var body: some View {
        Group {
            if let d = detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        // 海报 + 信息（安卓版样式）
                        HStack(alignment: .top, spacing: 12) {
                            PosterImage(urlString: d.vodPic)
                                .frame(width: 110, height: 154)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 6) {
                                let showName = { let n = Txt.clean(d.vodName); return n.isEmpty ? title : n }()
                                Text(showName)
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

                        if !sources.isEmpty {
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

                            // 选集网格（安卓版同款双列自适应网格）
                            if let eps = sources[selSource].episodes {
                                let cols = [GridItem(.adaptive(minimum: 90), spacing: 8)]
                                LazyVGrid(columns: cols, spacing: 8) {
                                    ForEach(eps) { ep in
                                        Button {
                                            resolving = ep
                                            play(ep)
                                        } label: {
                                            Text(Txt.clean(ep.name).isEmpty ? "播放" : Txt.clean(ep.name))
                                                .font(.system(size: 13))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 8)
                                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                                                .foregroundColor(resolving?.id == ep.id ? Color.red : .primary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }
                    .padding(.vertical)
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
        // 全屏沉浸播放（对齐安卓：无系统 sheet 标题栏）
        .fullScreenCover(isPresented: $showPlayer) {
            if let u = playerURL {
                FullScreenPlayer(title: Txt.clean(title), url: u, headers: playerHeaders)
            }
        }
        .overlay {
            if resolving != nil { ProgressView("线路解析中…").padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
        }
        .overlay {
            if let msg = resolveError {
                Text(msg)
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { resolveError = nil }
                    }
            }
        }
        .navigationTitle(Txt.clean(title))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if detail == nil { load() } }
    }

    private func lineName(_ src: VodSource) -> String {
        let pid = src.playerId ?? ""
        let name = PlayResolver.displayName(pid)
        return name.isEmpty ? "线路\(sources.firstIndex(where: { $0.id == src.id }).map { $0 + 1 } ?? 1)" : name
    }

    private func play(_ ep: Episode) {
        guard let raw = ep.url, selSource < sources.count else { return }
        let pid = sources[selSource].playerId ?? ""
        Task {
            do {
                let (u, hs) = try await PlayResolver.resolve(playerId: pid, raw: raw)
                playerURL = u
                playerHeaders = hs
                showPlayer = true
            } catch {
                resolveError = (error as? APIError)?.message ?? "线路解析失败，请换一条线路"
            }
            resolving = nil
        }
    }

    private func load() {
        error = nil
        Task {
            do {
                let d = try await APIClient.shared.get(VodDetail.self, path: "detail", query: ["vod_id": String(vodId)])
                detail = d
                sources = await PlayResolver.filterSources(d.sources)
                selSource = 0
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
