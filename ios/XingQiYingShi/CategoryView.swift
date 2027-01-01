import SwiftUI

// 分类页：/types 分类树 + /list 筛选列表
// - 青少年模式开启时隐藏敏感栏目（福利/传媒/吃瓜/午夜/滴滴，对齐安卓隐藏行为）
// - 滚动到底自动加载下一页（无需手动点按钮）
struct CategoryView: View {
    // 敏感栏目 type_id：6 福利 7 传媒 8 吃瓜 9 午夜 13 滴滴
    private let sensitiveIDs: Set<Int> = [6, 7, 8, 9, 13]

    @State private var types: [TypeItem] = []
    @State private var selType: TypeItem?
    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?

    private var teenMode: Bool { UserDefaults.standard.bool(forKey: "teenMode") }

    var body: some View {
        VStack(spacing: 0) {
            // 分类条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(types) { t in
                        Button {
                            selType = t; page = 1; hasMore = true; items = []; loadList()
                        } label: {
                            Text(t.typeName ?? "")
                                .font(.system(size: 14, weight: selType?.id == t.id ? .bold : .regular))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(selType?.id == t.id ? Color.red : Color(.secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 14))
                                .foregroundColor(selType?.id == t.id ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 8)

            if loading && items.isEmpty { ProgressView().frame(maxHeight: .infinity) }
            else if let e = error, items.isEmpty {
                Text(e).foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let cols = [GridItem(.adaptive(minimum: 105), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(items) { it in
                            NavigationLink { DetailView(vodId: it.vodId, title: it.vodName ?? "") } label: {
                                VodCard(item: it, width: 105)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)

                    // 触底哨兵：进入视口自动加载下一页
                    if !items.isEmpty && hasMore {
                        Color.clear.frame(height: 1)
                            .onAppear { loadMoreIfNeeded() }
                    }
                    if !items.isEmpty && !hasMore {
                        Text("没有更多了")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                            .padding(.vertical, 14)
                    }
                    if loading && !items.isEmpty {
                        ProgressView().padding(.vertical, 12)
                    }
                }
            }
        }
        .navigationTitle("分类")
        .onAppear {
            // 每次进入都刷新（青少年开关可能刚改过）
            loadTypes()
        }
    }

    private func loadTypes() {
        Task {
            do {
                let all = try await APIClient.shared.get([TypeItem].self, path: "types", query: [:])
                types = teenMode ? all.filter { !sensitiveIDs.contains($0.typeId) } : all
                if let cur = selType, types.contains(where: { $0.id == cur.id }) {
                    selType = cur
                } else {
                    selType = types.first
                    page = 1; hasMore = true; items = []
                }
                if selType != nil && items.isEmpty { loadList() }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func loadMoreIfNeeded() {
        guard !loading, hasMore, !items.isEmpty else { return }
        page += 1
        loadList()
    }

    private func loadList() {
        guard let t = selType else { return }
        loading = true; error = nil
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "list",
                    query: ["type_id": String(t.id), "page": String(page)])
                let resp = try VodPayload.unwrap(data)
                let list = resp.list ?? []
                if page == 1 { items = list } else { items += list }
                if let pc = resp.pageCount {
                    hasMore = page < pc
                } else {
                    hasMore = !list.isEmpty
                }
            } catch { self.error = error.localizedDescription; hasMore = false }
            loading = false
        }
    }
}
