import SwiftUI

// 分类页：/types 分类树 + /list 筛选列表
// - 青少年模式开启时隐藏敏感栏目（对齐安卓客户端隐藏行为）
// - 滑到列表末尾自动加载下一页
struct CategoryView: View {
    // 敏感栏目 type_id：6 福利 7 传媒 8 吃瓜 9 午夜 10 热舞 12 AI短剧 13 滴滴 14 嗒嗒
    private let sensitiveIDs: Set<Int> = [6, 7, 8, 9, 10, 12, 13, 14]

    @AppStorage("teenMode") private var teenMode = false
    @State private var types: [TypeItem] = []
    @State private var selTypeId: Int?
    @State private var items: [VodItem] = []
    // 网格点击（Button+隐藏 NavigationLink，规避 LazyVGrid 内联 NavigationLink 失效：
    // 分类页吃瓜等栏目首屏前几排点不动，与首页/推荐页同款方案 v0.3.5）
    @State private var gridItem: VodItem?
    @State private var gridNext: [VodItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    private var visibleTypes: [TypeItem] {
        var list = teenMode ? types.filter { !sensitiveIDs.contains($0.typeId) } : types
        // 嗒嗒（type_id 14）不在 /types 下发，安卓为客户端本地补 tab——对齐
        if !teenMode, !list.contains(where: { $0.typeId == 14 }) {
            list.append(TypeItem(typeId: 14, typeName: "嗒嗒"))
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            // 分类条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(visibleTypes) { t in
                        Button {
                            if selTypeId != t.typeId {
                                selTypeId = t.typeId
                                page = 1; hasMore = true; items = []
                                loadList()
                            }
                        } label: {
                            Text(t.typeName ?? "")
                                .font(.system(size: 14, weight: selTypeId == t.typeId ? .bold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(selTypeId == t.typeId ? Color.red : Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 14))
                                .foregroundColor(selTypeId == t.typeId ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 8)

            VodGridList(items: items, hasMore: hasMore, loading: loading,
                        typeId: selTypeId,
                        error: items.isEmpty ? error : nil,
                        onRetry: { page = 1; hasMore = true; items = []; loadList() },
                        onLoadMore: { loadMoreIfNeeded() },
                        onOpen: { item, _, next in
                            // push 动画进行中忽略新点击：避免连点时 destination 被换成后点的卡片（焦点错乱）
                            guard gridItem == nil else { return }
                            gridItem = item
                            gridNext = next
                        })
        }
        .navigationTitle("分类")
        .background(gridNavLink)
        .onAppear {
            if types.isEmpty { loadTypes() }
        }
        // 青少年开关变化时立即重算（@AppStorage 驱动，无需依赖页面重入）
        .onChange(of: teenMode) { _ in
            if let cur = selTypeId, !visibleTypes.contains(where: { $0.typeId == cur }) {
                selTypeId = visibleTypes.first?.typeId
                page = 1; hasMore = true; items = []
                loadList()
            }
        }
    }

    /// 网格点击的隐藏跳转：gridItem 非空即 push，返回时清空复位
    private var gridNavLink: some View {
        NavigationLink(
            destination: Group {
                if let g = gridItem {
                    DetailView(vodId: g.vodId, title: g.vodName ?? "",
                               listNext: gridNext, typeId: selTypeId)
                }
            },
            isActive: Binding(
                get: { gridItem != nil },
                set: { if !$0 { gridItem = nil; gridNext = [] } }
            ),
            label: { EmptyView() }
        )
        .hidden()
    }

    private func loadTypes() {
        Task {
            do {
                types = try await APIClient.shared.get([TypeItem].self, path: "types", query: [:])
                if selTypeId == nil || !visibleTypes.contains(where: { $0.typeId == selTypeId }) {
                    selTypeId = visibleTypes.first?.typeId
                }
                page = 1; hasMore = true; items = []
                loadList()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func loadMoreIfNeeded() {
        guard !loading, hasMore, !items.isEmpty else { return }
        page += 1
        loadList()
    }

    private func loadList() {
        guard let tid = selTypeId else { return }
        loading = true; error = nil
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "list",
                    query: ["type_id": String(tid), "page": String(page)])
                let resp = try VodPayload.unwrap(data)
                let list = resp.list ?? []
                if page == 1 { items = list } else { items += list }
                if let pc = resp.pageCount {
                    hasMore = page < pc
                } else {
                    hasMore = !list.isEmpty
                }
            } catch {
                self.error = error.localizedDescription
                if page > 1 { page -= 1 }  // 翻页失败回退页码，可再次触发
            }
            loading = false
        }
    }
}

// MARK: - 通用影片网格（分类页与首页「更多」列表页共用；滑到倒数第 4 项自动加载下一页）

struct VodGridList: View {
    let items: [VodItem]
    let hasMore: Bool
    let loading: Bool
    var typeId: Int? = nil
    var error: String? = nil
    var onRetry: (() -> Void)? = nil
    var onLoadMore: () -> Void
    /// 首页栏目 tab 传入：用 Button+隐藏 NavigationLink push（LazyVGrid 内 NavigationLink
    /// 在 `.id()` 重建后首屏会失效，表现为前几排点不动；与推荐页同款方案规避）
    var onOpen: ((VodItem, Int, [VodItem]) -> Void)? = nil

    var body: some View {
        Group {
            if items.isEmpty, loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty, let e = error {
                VStack(spacing: 12) {
                    Text(e).foregroundColor(.secondary)
                    if let r = onRetry {
                        Button("重试") { r() }.buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let cols = [GridItem(.adaptive(minimum: 105), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(items.indices, id: \.self) { idx in
                            let it = items[idx]
                            let next = idx + 1 < items.count ? Array(items[(idx + 1)...]) : []
                            Group {
                                if let onOpen {
                                    Button { onOpen(it, idx, next) } label: {
                                        // 撑满列宽 + contentShape：热区与卡片视觉完全一致，杜绝「焦点乱」
                                        VodCard(item: it, width: 105, stretch: true)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    NavigationLink {
                                        DetailView(vodId: it.vodId, title: it.vodName ?? "",
                                                   listNext: next, typeId: typeId)
                                    } label: {
                                        VodCard(item: it, width: 105, stretch: true)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .onAppear {
                                // 滑到倒数第 4 项触发加载下一页
                                if idx >= items.count - 4 { onLoadMore() }
                            }
                        }
                    }
                    .padding(.horizontal)

                    if loading && !items.isEmpty {
                        ProgressView().padding(.vertical, 12)
                    }
                    if !items.isEmpty && !hasMore {
                        Text("没有更多了")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                            .padding(.vertical, 14)
                    }
                }
            }
        }
    }
}

// MARK: - 栏目列表页（首页行「更多」进入，/list 分页 + 触底自动加载，无限下滑）

struct ListPage: View {
    let typeId: Int
    let title: String

    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VodGridList(items: items, hasMore: hasMore, loading: loading,
                    error: items.isEmpty ? error : nil,
                    onRetry: { page = 1; hasMore = true; items = []; loadList() },
                    onLoadMore: { loadMoreIfNeeded() })
            .navigationTitle(Txt.clean(title))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if items.isEmpty { loadList() } }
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
                if let pc = resp.pageCount {
                    hasMore = page < pc
                } else {
                    hasMore = !list.isEmpty
                }
            } catch {
                self.error = error.localizedDescription
                if page > 1 { page -= 1 }
            }
            loading = false
        }
    }
}
