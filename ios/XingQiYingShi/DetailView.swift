import SwiftUI

// 详情页：对齐安卓版（海报+信息、导演/主演、简介、线路 chips、选集网格、全屏播放）
struct DetailView: View {
    let vodId: Int
    let title: String

    @State private var detail: VodDetail?
    @State private var error: String?
    @State private var selSource = 0
    @State private var playerURL: URL?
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
                            AsyncImage(url: URL(string: d.vodPic ?? "")) { $0.image?.resizable().scaledToFill() }
                                .frame(width: 110, height: 154)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(d.vodName ?? title).font(.system(size: 18, weight: .bold))
                                if let s = d.vodScore, !s.isEmpty {
                                    Text("★ \(s)").foregroundColor(.orange)
                                }
                                Text([d.vodYear, d.vodArea, d.vodClass].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundColor(.gray)
                                if let r = d.vodRemarks, !r.isEmpty {
                                    Text(r).font(.system(size: 12)).foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal)

                        // 导演 / 主演（对齐安卓详情）
                        if let dir = d.vodDirector, !dir.isEmpty {
                            Text("导演：\(dir)")
                                .font(.system(size: 12)).foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.horizontal)
                        }
                        if let act = d.vodActor, !act.isEmpty {
                            Text("主演：\(act)")
                                .font(.system(size: 12)).foregroundColor(.secondary)
                                .lineLimit(2)
                                .padding(.horizontal)
                        }

                        // 简介（点击展开/收起）
                        if let c = d.vodContent, !c.isEmpty {
                            let plain = c.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                            Text(plain)
                                .font(.system(size: 13)).foregroundColor(.secondary)
                                .lineLimit(expandIntro ? nil : 3)
                                .padding(.horizontal)
                                .onTapGesture { expandIntro.toggle() }
                        }

                        if let srcs = d.sources, !srcs.isEmpty {
                            // 线路选择（安卓版 chips）
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(srcs.indices, id: \.self) { i in
                                        let src = srcs[i]
                                        Button {
                                            selSource = i
                                        } label: {
                                            Text(src.playerId ?? "线路\(i + 1)")
                                                .font(.system(size: 13, weight: selSource == i ? .bold : .regular))
                                                .padding(.horizontal, 12).padding(.vertical, 6)
                                                .background(selSource == i ? Color.red : Color.gray.opacity(0.15),
                                                            in: RoundedRectangle(cornerRadius: 14))
                                                .foregroundColor(selSource == i ? .white : .primary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal)
                            }

                            // 选集网格（安卓版同款双列自适应网格）
                            if let eps = srcs[selSource].episodes {
                                let cols = [GridItem(.adaptive(minimum: 80), spacing: 8)]
                                LazyVGrid(columns: cols, spacing: 8) {
                                    ForEach(eps) { ep in
                                        Button {
                                            resolving = ep
                                            play(ep)
                                        } label: {
                                            Text(ep.name ?? "播放")
                                                .font(.system(size: 13))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 8)
                                                .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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
                    Text(e).foregroundColor(.gray)
                    Button("重试") { load() }.buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
            }
        }
        // 全屏沉浸播放（对齐安卓：无系统 sheet 标题栏）
        .fullScreenCover(isPresented: $showPlayer) {
            if let u = playerURL {
                FullScreenPlayer(title: title, url: u)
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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if detail == nil { load() } }
    }

    private func play(_ ep: Episode) {
        guard let raw = ep.url else { return }
        Task {
            do {
                let u = try await PlayResolver.resolve(raw)
                playerURL = u
                showPlayer = true
            } catch {
                resolveError = "线路解析失败，请换一条线路"
            }
            resolving = nil
        }
    }

    private func load() {
        error = nil
        Task {
            do {
                detail = try await APIClient.shared.get(VodDetail.self, path: "detail", query: ["vod_id": String(vodId)])
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
