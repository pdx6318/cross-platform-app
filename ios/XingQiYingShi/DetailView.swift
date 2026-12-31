import SwiftUI

// 详情页：/detail → 简介 + 线路 + 选集，点击集数解析后播放
struct DetailView: View {
    let vodId: Int
    let title: String

    @State private var detail: VodDetail?
    @State private var error: String?
    @State private var selSource = 0
    @State private var playerURL: URL?
    @State private var resolving: Episode?

    var body: some View {
        Group {
            if let d = detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 12) {
                            AsyncImage(url: URL(string: d.vodPic ?? "")) { $0.image?.resizable().scaledToFill() }
                                .frame(width: 110, height: 154)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(d.vodName ?? title).font(.system(size: 18, weight: .bold))
                                if let s = d.vodScore, !s.isEmpty { Text("★ \(s)").foregroundColor(.orange) }
                                Text([d.vodYear, d.vodArea, d.vodClass].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: 12)).foregroundColor(.gray)
                                if let r = d.vodRemarks, !r.isEmpty {
                                    Text(r).font(.system(size: 12)).foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.horizontal)

                        if let c = d.vodContent, !c.isEmpty {
                            Text(c.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
                                .font(.system(size: 13)).foregroundColor(.secondary)
                                .lineLimit(4)
                                .padding(.horizontal)
                        }

                        if let srcs = d.sources, !srcs.isEmpty {
                            // 线路选择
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

                            // 选集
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
        .sheet(item: Binding(get: { playerURL.map { PlayerTarget(url: $0) } }, set: { _ in playerURL = nil })) { t in
            PlayerSheet(title: title, url: t.url)
        }
        .overlay {
            if resolving != nil { ProgressView("线路解析中…").padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if detail == nil { load() } }
    }

    struct PlayerTarget: Identifiable { let url: URL; var id: URL { url } }

    private func play(_ ep: Episode) {
        guard let raw = ep.url else { return }
        Task {
            do {
                playerURL = try await PlayResolver.resolve(raw)
            } catch {
                resolving = nil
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
