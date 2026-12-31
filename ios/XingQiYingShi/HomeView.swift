import SwiftUI

// 首页：/main 聚合
struct HomeView: View {
    @State private var rows: [HomeRow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var playing: VodItem?

    var body: some View {
        Group {
            if loading && rows.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let e = error, rows.isEmpty {
                VStack(spacing: 12) {
                    Text(e).foregroundColor(.gray)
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
        .navigationTitle("首页")
        .onAppear { if rows.isEmpty { load() } }
    }

    @ViewBuilder private func dest(_ item: VodItem) -> some View {
        DetailView(vodId: item.vodId, title: item.vodName ?? "")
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
