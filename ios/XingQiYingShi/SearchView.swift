import SwiftUI
import Combine

// 搜索页：对齐安卓搜索流程
// 输入 → /search/suggest 联想词（圆角卡片 + 关键词高亮）→ /list?wd= 结果网格分页
// 自建顶栏（返回 + 搜索框 + 搜索按钮），隐藏系统导航栏，避免标题/输入框/内容互相叠在一起
struct SearchView: View {
    @Environment(\.dismiss) private var dismiss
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

    private var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespaces)
    }
    /// 正在输入新词且拿到联想词时展示建议列表（覆盖旧结果）
    private var showSuggest: Bool {
        !suggestions.isEmpty && !searching && trimmedKeyword != searchedKeyword
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.5)
            content
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            // 等页面转场结束再拉键盘，避免输入框被顶偏
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if keyword.isEmpty { focused = true }
            }
        }
        .onChange(of: keyword) { kw in fetchSuggest(kw) }
    }

    // MARK: - 顶部搜索栏（单行：返回 + 输入框 + 搜索）

    private var searchBar: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 34, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                TextField("搜索你想看的", text: $keyword)
                    .font(.system(size: 15))
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { search() }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        suggestions = []
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))

            Button("搜索") { search() }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(trimmedKeyword.isEmpty ? .secondary : .red)
                .disabled(trimmedKeyword.isEmpty)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    // MARK: - 内容区

    @ViewBuilder
    private var content: some View {
        if showSuggest {
            suggestionList
        } else if searching || !searchedKeyword.isEmpty || error != nil || !items.isEmpty {
            resultArea
        } else {
            idleView
        }
    }

    /// 空态：刚进搜索页还没输入
    private var idleView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 42, weight: .light))
                .foregroundColor(.secondary.opacity(0.45))
            Text("输入片名或演员名开始搜索")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 联想词：圆角卡片列表，关键词红色高亮，最多 20 条，可滚动
    private var suggestionList: some View {
        let shown = Array(suggestions.prefix(20).enumerated())
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("搜索建议")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)

                VStack(spacing: 0) {
                    ForEach(shown, id: \.offset) { idx, s in
                        Button {
                            keyword = s
                            search()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 13))
                                    .foregroundColor(.secondary)
                                highlighted(s)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.left")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary.opacity(0.7))
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < shown.count - 1 {
                            Divider().padding(.leading, 38)
                        }
                    }
                }
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// 关键词部分标红，其余正常色
    private func highlighted(_ s: String) -> Text {
        let text = Txt.clean(s)
        let kw = trimmedKeyword
        guard !kw.isEmpty,
              let r = text.range(of: kw, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return Text(text)
                .font(.system(size: 15))
                .foregroundColor(.primary)
        }
        let pre = String(text[..<r.lowerBound])
        let hit = String(text[r])
        let suf = String(text[r.upperBound...])
        return Text(pre).font(.system(size: 15)).foregroundColor(.primary)
            + Text(hit).font(.system(size: 15, weight: .semibold)).foregroundColor(.red)
            + Text(suf).font(.system(size: 15)).foregroundColor(.primary)
    }

    /// 结果区：网格 / 无结果 / 失败重试
    @ViewBuilder
    private var resultArea: some View {
        if items.isEmpty, !searching, error == nil, !searchedKeyword.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "film")
                    .font(.system(size: 40, weight: .light))
                    .foregroundColor(.secondary.opacity(0.45))
                Text("没有找到「\(searchedKeyword)」相关内容")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                Text("换个关键词再试试")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary.opacity(0.8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
        } else {
            VodGridList(items: items, hasMore: hasMore, loading: searching,
                        error: items.isEmpty ? error : nil,
                        onRetry: { page = 1; hasMore = false; items = []; search() },
                        onLoadMore: { loadMoreIfNeeded() })
        }
    }

    // MARK: - 逻辑：联想 / 搜索 / 分页（与原实现一致）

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
        error = nil
        doSearch(page: 1, append: false)
    }

    private func doSearch(page p: Int, append: Bool) {
        let wd = trimmedKeyword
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
