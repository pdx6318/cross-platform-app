import SwiftUI

// 首页：安卓风红色顶栏 + /main 聚合
struct HomeView: View {
    @State private var rows: [HomeRow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: VodItem?

    var body: some View {
        VStack(spacing: 0) {
            // 安卓版同款红色顶栏
            HStack(spacing: 8) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.white)
                Text("星期几影视")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17))
                    .foregroundColor(.white.opacity(0.9))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.red)

            Group {
                if loading && rows.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let e = error, rows.isEmpty {
                    VStack(spacing: 12) {
                        Text(e).foregroundColor(.secondary)
                        Button("重试") { load() }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 18) {
                            ForEach(rows) { row in
                                HomeRowView(row: row) { item in playing = item }
                            }
                        }
                        .padding(.vertical)
                    }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(
            NavigationLink(
                destination: Group {
                    if let p = playing { DetailView(vodId: p.vodId, title: p.vodName ?? "") }
                },
                isActive: Binding(get: { playing != nil }, set: { if !$0 { playing = nil } }),
                label: { EmptyView() }
            )
            .hidden()
        )
        .onAppear { if rows.isEmpty { load() } }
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
}
