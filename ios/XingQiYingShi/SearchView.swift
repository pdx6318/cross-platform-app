import SwiftUI
import Combine

// 搜索页：对齐安卓搜索流程
// 输入 → /search/suggest 联想词 → /list?wd= 结果网格分页
struct SearchView: View {
    @State private var keyword = ""
    @State private var suggestions: [String] = []
    @State private var items: [VodItem] = []
    @State private var page = 1
    @State private var hasMore = false
    @State private var searching = false
    @State private var error: String?
    @State private var searchedKeyword = ""
    @FocusState private var focused: Bool
    @State private var suggestTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            // 顶部搜索栏（返回 + 输入框 + 搜索按钮）
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                    TextField("搜索你想看的", text: $keyword)
                        .font(.system(size: 15))
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { search() }
                    if !keyword.isEmpty {
                        Button { keyword = ""; suggestions = [] } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 18))

                Button("搜索") { search() }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.red)
                    .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // 联想词（未搜索时展示）
            if !suggestions.isEmpty && searchedKeyword.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.self) { s in
                        Button {
                            keyword = s
                            search()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                Text(Txt.clean(s)).font(.system(size: 14)).foregroundColor(.primary)
                                Spacer()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        Divider().padding(.leading, 36)
                    }
                }
                Spacer()
            } else {
                // 结果网格
                VodGridList(items: items, hasMore: hasMore, loading: searching,
                            error: items.isEmpty ? error : nil,
                            onRetry: { page = 1; hasMore = false; items = []; search() },
                            onLoadMore: { loadMoreIfNeeded() })
            }
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { focused = true }
        .onChange(of: keyword) { kw in fetchSuggest(kw) }
    }

    // 联想词防抖 300ms
    private func fetchSuggest(_ kw: String) {
        suggestTask?.cancel()
        let trimmed = kw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { suggestions = []; return }
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            do {
                let data = try await APIClient.shared.rawGet(path: "search/suggest",
                                                             query: ["wd": trimmed])
                // data 为字符串数组
                if let arr = try JSONSerialization.jsonObject(with: data) as? [String] {
                    if !Task.isCancelled { suggestions = arr }
                }
            } catch { /* 联想失败静默 */ }
        }
    }

    private func loadMoreIfNeeded() {
        guard !searching, hasMore, !items.isEmpty else { return }
        page += 1
        doSearch(page: page, append: true)
    }

    private func search() {
        focused = false
        suggestions = []
        page = 1
        hasMore = false
        items = []
        doSearch(page: 1, append: false)
    }

    private func doSearch(page p: Int, append: Bool) {
        let wd = keyword.trimmingCharacters(in: .whitespaces)
        guard !wd.isEmpty else { return }
        searching = true
        error = nil
        searchedKeyword = append ? searchedKeyword : ""
        Task {
            do {
                let data = try await APIClient.shared.rawGet(path: "list",
                    query: ["wd": wd, "page": String(p)])
                let resp = try VodPayload.unwrap(data)
                let list = resp.list ?? []
                if append { items += list } else { items = list; searchedKeyword = wd }
                if let pc = resp.pageCount { hasMore = p < pc } else { hasMore = !list.isEmpty }
            } catch {
                self.error = error.localizedDescription
                if p > 1 { page = p - 1 }
            }
            searching = false
        }
    }
}
