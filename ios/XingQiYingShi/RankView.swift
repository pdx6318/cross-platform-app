import SwiftUI

// 榜单页：对齐安卓榜单页结构
// 顶部横滑榜单 tab（电影榜/剧集榜/综艺榜/动漫榜/短剧榜，/rank type_id 1-5）
// 副标题「根据当前热度整理 不定时更新」+ 竖图/横图切换
// 竖图：排名角标列表卡（封面+标题+年份/地区/类型 chips+简介+演员）
// 横图：两列横向封面网格
struct RankView: View {
    // 基础榜单（全员可见）
    private let baseTabs: [(name: String, typeId: Int)] = [
        ("电影榜", 1), ("剧集榜", 2), ("综艺榜", 3), ("动漫榜", 4), ("短剧榜", 5),
    ]
    // 敏感榜单（青少年模式开启时隐藏，关闭后出现，对齐安卓榜单页）
    private let sensitiveTabs: [(name: String, typeId: Int)] = [
        ("热舞榜", 6), ("传媒榜", 7), ("吃瓜榜", 8), ("福利榜", 9), ("午夜榜", 10),
    ]
    @AppStorage("teenMode") private var teenMode = false

    private var tabs: [(name: String, typeId: Int)] {
        teenMode ? baseTabs : baseTabs + sensitiveTabs
    }

    @State private var selTab = 0
    @State private var vertical = true          // 竖图 / 横图
    @State private var cache: [Int: [RankItem]] = [:]   // typeId -> 已拉数据
    @State private var loading = false
    @State private var error: String?
    @State private var playing: RankItem?

    var body: some View {
        VStack(spacing: 0) {
            // 榜单 tab 横滑
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(Array(tabs.enumerated()), id: \.element.name) { idx, tab in
                        Button {
                            selTab = idx
                            load()
                        } label: {
                            VStack(spacing: 4) {
                                Text(tab.name)
                                    .font(.system(size: 16,
                                                  weight: selTab == idx ? .bold : .regular))
                                    .foregroundColor(selTab == idx ? .red : .primary)
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Color.red)
                                    .frame(width: 20, height: 3)
                                    .opacity(selTab == idx ? 1 : 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 15)
            }
            .padding(.vertical, 10)

            // 副标题 + 竖图/横图切换
            HStack(spacing: 8) {
                Text("根据当前热度整理 不定时更新")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                Spacer()
                HStack(spacing: 0) {
                    segBtn("竖图", selected: vertical) { vertical = true }
                    segBtn("横图", selected: !vertical) { vertical = false }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 15)
            .padding(.bottom, 10)

            // 榜单内容
            if loading && (cache[selTypeId]?.isEmpty ?? true) {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let e = error, (cache[selTypeId]?.isEmpty ?? true) {
                VStack(spacing: 12) {
                    Text(e).foregroundColor(.secondary)
                    Button("重试") { load() }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vertical {
                verticalList
            } else {
                horizontalGrid
            }
        }
        .navigationTitle("榜单")
        .navigationBarTitleDisplayMode(.inline)
        .background(
            NavigationLink(
                destination: Group {
                    if let p = playing {
                        DetailView(vodId: p.vodId, title: p.vodName ?? "")
                    }
                },
                isActive: Binding(get: { playing != nil }, set: { if !$0 { playing = nil } }),
                label: { EmptyView() }
            )
            .hidden()
        )
        .onAppear { load() }
        // 青少年模式开关切换时：tab 集变化，越界回退到第一个并刷新当前榜
        .onChange(of: teenMode) { _ in
            if selTab >= tabs.count { selTab = 0 }
            load()
        }
    }

    private var selTypeId: Int { tabs[selTab].typeId }

    // MARK: - 竖图列表（排名角标卡）

    private var verticalList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                let items = cache[selTypeId] ?? []
                ForEach(Array(items.enumerated()), id: \.element.vodId) { idx, it in
                    Button { playing = it } label: {
                        RankCard(rank: idx + 1, item: it)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 15)
            .padding(.bottom, 20)
        }
    }

    // MARK: - 横图网格

    private var horizontalGrid: some View {
        ScrollView {
            let cols = [GridItem(.adaptive(minimum: 160), spacing: 10)]
            LazyVGrid(columns: cols, spacing: 12) {
                let items = cache[selTypeId] ?? []
                ForEach(Array(items.enumerated()), id: \.element.vodId) { idx, it in
                    Button { playing = it } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            PosterImage(urlString: it.vodPic, placeholderText: it.vodName)
                                .frame(height: 92)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .topLeading) {
                                    rankBadge(idx + 1)
                                        .padding(4)
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    if let r = it.vodRemarks, !r.isEmpty {
                                        Text(Txt.clean(r))
                                            .font(.system(size: 10))
                                            .padding(.horizontal, 4).padding(.vertical, 2)
                                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                                            .foregroundColor(.white)
                                            .padding(3)
                                    }
                                }
                            Text(Txt.clean(it.vodName))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 15)
            .padding(.bottom, 20)
        }
    }

    private func segBtn(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(selected ? Color.red : Color.clear,
                            in: RoundedRectangle(cornerRadius: 14))
                .foregroundColor(selected ? .white : .secondary)
        }
        .buttonStyle(.plain)
    }

    // 排名角标：1/2/3 金银铜，其余灰
    private func rankBadge(_ rank: Int) -> some View {
        Text(String(rank))
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 22, height: 22)
            .background(rankColor(rank), in: RoundedRectangle(cornerRadius: 6))
    }

    private func rankColor(_ rank: Int) -> Color {
        switch rank {
        case 1: return Color(red: 1.0, green: 0.60, blue: 0.0)   // 金橙
        case 2: return Color(red: 0.95, green: 0.42, blue: 0.20) // 橙红
        case 3: return Color(red: 0.90, green: 0.30, blue: 0.15) // 红橙
        default: return Color.gray.opacity(0.85)
        }
    }

    private func load() {
        let tid = selTypeId
        if cache[tid]?.isEmpty == false { return }   // 已有缓存
        loading = true; error = nil
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "rank",
                    query: ["type_id": String(tid), "order": "day"])
                let list = try JSONDecoder().decode([RankItem].self, from: data)
                cache[tid] = list
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

// 榜单竖图卡片（排名角标 + 封面 + 信息区，对齐安卓榜单卡）
struct RankCard: View {
    let rank: Int
    let item: RankItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topLeading) {
                PosterImage(urlString: item.vodPic, placeholderText: item.vodName)
                    .frame(width: 96, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(String(rank))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
                    .background(rankBg, in: RoundedRectangle(cornerRadius: 6))
                    .padding(5)
            }
            .overlay(alignment: .bottom) {
                if let r = item.vodRemarks, !r.isEmpty {
                    Text(Txt.clean(r))
                        .font(.system(size: 10))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .frame(maxWidth: .infinity)
                        .background(.black.opacity(0.65))
                        .foregroundColor(.white)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(Txt.clean(item.vodName))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "flame.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.red)
                }

                // 年份 / 地区 / 类型 chips
                HStack(spacing: 6) {
                    if let y = item.vodYear, !y.isEmpty {
                        chip(Txt.clean(y), highlight: true)
                    }
                    if let a = item.vodArea, !a.isEmpty {
                        chip(Txt.clean(a))
                    }
                    ForEach((item.vodClass ?? "").split(separator: ",").prefix(2), id: \.self) {
                        chip(Txt.clean(String($0)))
                    }
                }

                if let b = item.vodBlurb, !b.isEmpty {
                    Text(Txt.clean(b))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                if let actors = item.vodActor, !actors.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(actors.split(separator: ",").prefix(6), id: \.self) {
                                chip(Txt.clean(String($0)))
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var rankBg: Color {
        switch rank {
        case 1: return Color(red: 1.0, green: 0.60, blue: 0.0)
        case 2: return Color(red: 0.95, green: 0.42, blue: 0.20)
        case 3: return Color(red: 0.90, green: 0.30, blue: 0.15)
        default: return Color.gray.opacity(0.85)
        }
    }

    private func chip(_ text: String, highlight: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 11))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(highlight ? Color.red.opacity(0.14) : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 5))
            .foregroundColor(highlight ? .red : .secondary)
            .lineLimit(1)
    }
}
