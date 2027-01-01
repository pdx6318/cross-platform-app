import SwiftUI

// 首页：对齐安卓 1.7.0 首页结构
// 顶部红色渐变区（44pt 搜索胶囊 + 下载/历史图标 + 分类 tab 横滑）
// 内容：推荐 tab = /main 聚合行；分类 tab = /list 无限网格；底部悬浮「继续观看」卡
struct HomeView: View {
    // 首页 tab：推荐 + 主分类（青少年模式下过滤敏感栏目）
    private let sensitiveIDs: Set<Int> = [6, 7, 8, 9, 10, 12, 13, 14]
    @AppStorage("teenMode") private var teenMode = false

    @State private var rows: [HomeRow] = []
    @State private var types: [TypeItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: VodItem?
    @State private var moreRow: HomeRow?
    @State private var showSearch = false
    @State private var showHistory = false
    @State private var showDownload = false
    @State private var selTab = 0          // 0 = 推荐，>=1 对应 cats[idx-1]
    @StateObject private var history = HistoryStore.shared

    // 分类 tab（/types 主分类，客户端补嗒嗒对齐安卓）
    private var cats: [TypeItem] {
        var list = teenMode ? types.filter { !sensitiveIDs.contains($0.typeId) } : types
        if !teenMode, !list.contains(where: { $0.typeId == 14 }) {
            list.append(TypeItem(typeId: 14, typeName: "嗒嗒"))
        }
        return list
    }
    private var tabNames: [String] { ["推荐"] + cats.compactMap { $0.typeName.map(Txt.clean) } }

    private static let topGradient = LinearGradient(
        colors: [Color(red: 0.85, green: 0.12, blue: 0.12),
                 Color(red: 0.72, green: 0.09, blue: 0.09)],
        startPoint: .top, endPoint: .bottom)

    var body: some View {
        GeometryReader { geo in
            let topInset = geo.safeAreaInsets.top
            ZStack(alignment: .top) {
                backgroundLayer(inset: topInset)
                contentColumn
                    .padding(.top, topInset)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) { continueCard }
        .toolbar(.hidden, for: .navigationBar)
        .background(navLinkPlaying)
        .background(navLinkMore)
        .background(NavigationLink(destination: SearchView(),
                                   isActive: $showSearch, label: { EmptyView() }).hidden())
        .background(NavigationLink(destination: HistoryView(),
                                   isActive: $showHistory, label: { EmptyView() }).hidden())
        .background(NavigationLink(destination: DownloadView(),
                                   isActive: $showDownload, label: { EmptyView() }).hidden())
        .onAppear {
            if rows.isEmpty { load() }
            if types.isEmpty { loadTypes() }
            history.reloadIfNeeded()
        }
    }

    // 背景层：顶部红色渐变（延伸进状态栏），其余系统底色
    private func backgroundLayer(inset: CGFloat) -> some View {
        VStack(spacing: 0) {
            Self.topGradient.frame(height: inset + 92)
            Color(.systemBackground)
        }
        .ignoresSafeArea(edges: .top)
    }

    // 内容列：顶部区 + 左右滑动的 tab 页
    private var contentColumn: some View {
        VStack(spacing: 0) {
            topArea
            mainContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mainContent: some View {
        Group {
            if loading && rows.isEmpty && types.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let e = error, rows.isEmpty, types.isEmpty {
                VStack(spacing: 12) {
                    Text(e).foregroundColor(.secondary)
                    Button("重试") { load() }.buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                homePager
            }
        }
    }

    private var homePager: some View {
        TabView(selection: $selTab) {
            recommendPage.tag(0)
            ForEach(Array(cats.enumerated()), id: \.element.typeId) { pair in
                HomeCategoryTab(typeId: pair.element.typeId)
                    .tag(pair.offset + 1)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    // 继续观看悬浮卡（对齐安卓 historyItemLayout）
    @ViewBuilder
    private var continueCard: some View {
        if let h = history.items.first {
            ContinueWatchingCard(item: h,
                                 onClose: { history.remove(vodId: h.vodId) },
                                 onTap: {
                                     playing = VodItem(vodId: h.vodId, vodName: h.title, vodPic: h.pic)
                                 })
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
    }

    private var navLinkPlaying: some View {
        NavigationLink(
            destination: Group { if let p = playing { DetailView(vodId: p.vodId, title: p.vodName ?? "") } },
            isActive: Binding(get: { playing != nil }, set: { if !$0 { playing = nil } }),
            label: { EmptyView() }
        )
        .hidden()
    }

    private var navLinkMore: some View {
        NavigationLink(
            destination: Group {
                if let m = moreRow, let tid = m.typeId, tid > 0 {
                    ListPage(typeId: tid, title: m.title ?? "")
                }
            },
            isActive: Binding(get: { moreRow != nil }, set: { if !$0 { moreRow = nil } }),
            label: { EmptyView() }
        )
        .hidden()
    }

    // MARK: - 顶部（搜索胶囊 + 下载 + 历史 + 分类 tab）

    private var topArea: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // 搜索胶囊（点击进搜索页）
                Button { showSearch = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15))
                            .foregroundColor(.secondary)
                        Text("搜索你想看的")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(.leading, 10)
                    .frame(height: 32)
                    .background(Color(.systemBackground).opacity(0.92),
                                in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)

                // 下载
                Button { showDownload = true } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 19))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 44)
                }
                .buttonStyle(.plain)
                // 历史
                Button { showHistory = true } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 19))
                        .foregroundColor(.white)
                        .frame(width: 41, height: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 15)

            // 分类 tab 横滑（选中白色加粗+底部指示条，未选 70% 白）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 18) {
                    ForEach(Array(tabNames.enumerated()), id: \.offset) { idx, name in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { selTab = idx }
                        } label: {
                            VStack(spacing: 3) {
                                Text(name)
                                    .font(.system(size: 15,
                                                  weight: selTab == idx ? .bold : .regular))
                                    .foregroundColor(.white.opacity(selTab == idx ? 1.0 : 0.72))
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Color.white)
                                    .frame(width: 18, height: 3)
                                    .opacity(selTab == idx ? 1 : 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 15)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - 推荐 tab（/main 聚合行）

    private var recommendPage: some View {
        ScrollView {
            LazyVStack(spacing: 18) {
                ForEach(rows) { row in
                    HomeRowView(row: row, onTap: { playing = $0 },
                                onMore: { moreRow = $0 })
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 90)
        }
    }

    private func load() {
        loading = true; error = nil
        Task {
            do {
                rows = try await APIClient.shared.get([HomeRow].self, path: "main", query: [:])
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func loadTypes() {
        Task {
            do {
                types = try await APIClient.shared.get([TypeItem].self, path: "types", query: [:])
            } catch {
                // 分类拉取失败时仅显示推荐 tab
                self.types = []
            }
        }
    }
}

// MARK: - 首页分类 tab 内嵌网格（/list 分页无限下滑，左右滑动可切 tab）

struct HomeCategoryTab: View {
    let typeId: Int

    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?
    @State private var loadedOnce = false

    var body: some View {
        VodGridList(items: items, hasMore: hasMore, loading: loading,
                    error: items.isEmpty ? error : nil,
                    onRetry: { page = 1; hasMore = true; items = []; loadList() },
                    onLoadMore: { loadMoreIfNeeded() })
            .onAppear { if !loadedOnce { loadedOnce = true; loadList() } }
    }

    private func loadMoreIfNeeded() {
        guard !loading, hasMore, !items.isEmpty else { return }
        page += 1
        loadList()
    }

    private func loadList() {
        loading = true; error = nil
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "list",
                    query: ["type_id": String(typeId), "page": String(page)])
                let resp = try VodPayload.unwrap(data)
                let list = resp.list ?? []
                if page == 1 { items = list } else { items += list }
                if let pc = resp.pageCount { hasMore = page < pc } else { hasMore = !list.isEmpty }
            } catch {
                self.error = error.localizedDescription
                if page > 1 { page -= 1 }
            }
            loading = false
        }
    }
}

// MARK: - 继续观看悬浮卡（对齐安卓 historyItemLayout CardView）

struct ContinueWatchingCard: View {
    let item: HistoryItem
    let onClose: () -> Void
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PosterImage(urlString: item.pic, placeholderText: item.title)
                .frame(width: 80, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text("看到：\(item.epName)")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onTap) {
                Text("继续观看")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06)))
    }
}
