import SwiftUI

// 分类页：/types 分类树 + /list 筛选列表
struct CategoryView: View {
    @State private var types: [TypeItem] = []
    @State private var selType: TypeItem?
    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var loading = false
    @State private var error: String?
    @State private var playing: VodItem?

    var body: some View {
        VStack(spacing: 0) {
            // 分类条
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(types) { t in
                        Button {
                            selType = t; page = 1; items = []; loadList()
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

                    if !items.isEmpty {
                        Button {
                            page += 1; loadList()
                        } label: {
                            if loading { ProgressView() } else { Text("加载更多") }
                        }
                        .padding(.vertical, 14)
                    }
                }
            }
        }
        .navigationTitle("分类")
        .onAppear {
            if types.isEmpty { loadTypes() }
        }
    }

    private func loadTypes() {
        Task {
            do { types = try await APIClient.shared.get([TypeItem].self, path: "types", query: [:])
                 if let first = types.first { selType = first; loadList() } }
            catch { self.error = error.localizedDescription }
        }
    }

    private func loadList() {
        guard let t = selType else { return }
        loading = true; error = nil
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "list",
                    query: ["type_id": String(t.id), "page": String(page)])
                let resp = try VodPayload.unwrap(data)
                items = (page == 1) ? (resp.list ?? []) : items + (resp.list ?? [])
            } catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}
