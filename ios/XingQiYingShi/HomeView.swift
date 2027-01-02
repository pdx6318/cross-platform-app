import SwiftUI

// 首页：对齐安卓 1.7.0 首页结构
// 顶部红色渐变区（44pt 搜索胶囊 + 下载/历史图标 + 分类 tab 横滑）
// 内容：推荐 tab = /main 聚合行；分类 tab = /list 无限网格；底部悬浮「继续观看」卡
//
// 栏目切换 v0.1.8 重写：不再用 TabView(.page) 承载页面（分类异步到达时动态插页会让
// UIPageViewController 下标错位 → 点栏目焦点不对、要点好几次）。改为「自己管 selTab +
// 只渲染当前栏目内容 + 左右滑动手势切栏目」，点哪个就是哪个。
struct HomeView: View {
    // 首页 tab：推荐 + 主分类（青少年模式下过滤敏感栏目）
    private let sensitiveIDs: Set<Int> = [6, 7, 8, 9, 10, 12, 13, 14]
    @AppStorage("teenMode") private var teenMode = false

    @State private var rows: [HomeRow] = []
    @State private var types: [TypeItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: VodItem?
    /// 从「继续观看」悬浮卡进入时携带的续播集数与秒数
    @State private var resumeHistory: HistoryItem?
    // 栏目 tab 网格点击（Button+隐藏 NavigationLink，规避 LazyVGrid 首屏 NavigationLink 失效）
    @State private var gridItem: VodItem?
    @State private var gridNext: [VodItem] = []
    @State private var gridTypeId: Int?
    @State private var gridActive = false
    @State private var moreRow: HomeRow?
    @State private var showSearch = false
    @State private var showHistory = false
    @State private var showDownload = false
    @State private var selTab = 0          // 0 = 推荐，>=1 对应 cats[idx-1]
    /// 栏目切换过渡方向：新内容从哪条边滑入（左滑看右边栏目 → 从右滑入）
    @State private var tabEdge: Edge = .trailing
    @StateObject private var history = HistoryStore.shared

    // 分类 tab（/types 主分类，客户端补嗒嗒对齐安卓）
    // /types 还没回来时不臆造「嗒嗒」，避免栏目列表先少后多导致下标漂移
    private var cats: [TypeItem] {
        if types.isEmpty { return [] }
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
        VStack(spacing: 0) {
            topArea
                .background(alignment: .top) {
                    // 红色渐变只画在顶栏区域，并向上延伸铺满状态栏背后
                    Self.topGradient.ignoresSafeArea(edges: .top)
                }
            mainContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 顶栏以下固定系统底色（暗色模式纯黑，不再出现额外空白/异色）
        .background(Color(.systemBackground).ignoresSafeArea())
        .overlay(alignment: .bottom) { continueCard }
        .toolbar(.hidden, for: .navigationBar)
        .background(navLinkPlaying)
        .background(navLinkGrid)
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
        .onChange(of: teenMode) { _ in
            // 青少年模式切换后栏目列表会变，回到推荐避免下标越界
            if selTab > cats.count { selTab = 0 }
        }
    }

    // 内容列：顶部区 + 当前栏目内容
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
                // ZStack 承载切换动画：新旧栏目内容在过渡期间重叠，滑入+淡出圆滑衔接（v0.3.9）
                ZStack {
                    pageContent
                        .id(pageKey)
                        .transition(pageTransition)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .simultaneousGesture(swipeTabGesture)
            }
        }
    }

    // 当前栏目内容：推荐页 或 对应分类网格（点哪个 tab 就显示哪个）
    @ViewBuilder
    private var pageContent: some View {
        if let tid = currentTypeId {
            HomeCategoryTab(typeId: tid,
                            onOpen: { item, _, next in
                                gridItem = item
                                gridNext = next
                                gridTypeId = tid
                                gridActive = true
                            })
        } else {
            recommendPage
        }
    }

    /// 栏目内容标识：推荐 / 分类（变化时触发滑入过渡，替代旧 .id(tid) 强制重建）
    private var pageKey: String {
        currentTypeId.map { "cat-\($0)" } ?? "recommend"
    }

    /// 栏目切换过渡：新页带方向轻位移滑入、旧页反向轻移淡出（全宽平移观感生硬，v0.3.10 改柔）
    private var pageTransition: AnyTransition {
        let inX: CGFloat = tabEdge == .trailing ? 90 : -90
        let outX: CGFloat = tabEdge == .trailing ? -70 : 70
        return .asymmetric(
            insertion: .offset(x: inX).combined(with: .opacity),
            removal: .offset(x: outX).combined(with: .opacity))
    }

    /// 统一的栏目切换入口：按切换方向设置过渡方向 + 动画改变 selTab
    private func switchTab(to idx: Int, forward: Bool? = nil) {
        guard idx != selTab else { return }
        let goForward = forward ?? (idx > selTab)
        tabEdge = goForward ? .trailing : .leading
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { selTab = idx }
    }

    private var currentTypeId: Int? {
        guard selTab >= 1, selTab - 1 < cats.count else { return nil }
        return cats[selTab - 1].typeId
    }

    // 左右滑动切栏目（纵向滚动不受影响：只在明显横向滑动时切）
    private var swipeTabGesture: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { v in
                let dx = v.translation.width
                let dy = v.translation.height
                guard abs(dx) > 70, abs(dx) > abs(dy) * 1.6 else { return }
                var next = selTab
                let forward: Bool
                if dx < 0 { next += 1; forward = true } else { next -= 1; forward = false }
                if next >= 0 && next <= cats.count {
                    switchTab(to: next, forward: forward)
                }
            }
    }

    // 继续观看悬浮卡（对齐安卓 historyItemLayout）；候选只取最近 2 条，x 掉不再自动冒出
    @ViewBuilder
    private var continueCard: some View {
        if let h = history.continueCandidates.first {
            ContinueWatchingCard(item: h,
                                 onClose: { history.dismissFromHome(vodId: h.vodId) },
                                 onTap: {
                                     resumeHistory = h
                                     playing = VodItem(vodId: h.vodId, vodName: h.title, vodPic: h.pic)
                                 })
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
    }

    private var navLinkPlaying: some View {
        NavigationLink(
            destination: Group {
                if let p = playing {
                    DetailView(vodId: p.vodId, title: p.vodName ?? "",
                               resumeEpName: resumeHistory?.epName,
                               resumeSeconds: resumeHistory?.progressSeconds ?? 0)
                }
            },
            isActive: Binding(get: { playing != nil },
                              set: { if !$0 { playing = nil; resumeHistory = nil } }),
            label: { EmptyView() }
        )
        .hidden()
    }

    private var navLinkGrid: some View {
        NavigationLink(
            destination: Group {
                if let g = gridItem {
                    DetailView(vodId: g.vodId, title: g.vodName ?? "",
                               listNext: gridNext, typeId: gridTypeId)
                }
            },
            isActive: Binding(get: { gridActive },
                              set: { if !$0 { gridActive = false; gridItem = nil; gridNext = [] } }),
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
                // 搜索胶囊（点击进搜索页；固定白底对齐安卓）
                Button { showSearch = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15))
                            .foregroundColor(Color(white: 0.45))
                        Text("搜索你想看的")
                            .font(.system(size: 14))
                            .foregroundColor(Color(white: 0.45))
                        Spacer()
                    }
                    .padding(.leading, 10)
                    .frame(height: 32)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)

                // 下载
                Button { showDownload = true } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 19))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 历史
                Button { showHistory = true } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 19))
                        .foregroundColor(.white)
                        .frame(width: 41, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 15)

            // 分类 tab 横滑（选中白色加粗+底部指示条，未选 70% 白）
            ScrollView(.horizontal, showsIndicators: false) {
                ScrollViewReader { proxy in
                    HStack(spacing: 18) {
                        ForEach(Array(tabNames.enumerated()), id: \.offset) { idx, name in
                            Button {
                                switchTab(to: idx)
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
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(idx)
                        }
                    }
                    .padding(.horizontal, 15)
                    .padding(.top, 1)
                    .onChange(of: selTab) { v in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(v, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 推荐 tab（/main 聚合行）

    private var recommendPage: some View {
        ScrollView {
            // 首页仅 6 行×少量卡片，用即时 VStack 渲染：
            // LazyVStack 在切页/返回时会剔除顶部已渲染行，造成顶部大片空白
            VStack(spacing: 18) {
                ForEach(rows) { row in
                    HomeRowView(row: row, onTap: { resumeHistory = nil; playing = $0 },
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

// MARK: - 首页分类 tab 内嵌网格（/list 分页无限下滑）

struct HomeCategoryTab: View {
    let typeId: Int
    var onOpen: ((VodItem, Int, [VodItem]) -> Void)? = nil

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
                    onLoadMore: { loadMoreIfNeeded() },
                    onOpen: onOpen)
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

    private var progressText: String {
        let base = "看到：\(item.epName)"
        guard item.progressSeconds > 1 else { return base }
        let m = Int(item.progressSeconds) / 60
        let s = Int(item.progressSeconds) % 60
        return String(format: "%@ · %02d:%02d", base, m, s)
    }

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
                Text(progressText)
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
