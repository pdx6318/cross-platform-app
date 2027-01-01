import SwiftUI

// 我的页：对齐安卓图3 —— 播放历史横滑卡（查看更多）+ 常用功能卡（我的收藏/我的下载/设置）
struct MineView: View {
    @StateObject private var history = HistoryStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // ===== 播放历史卡 =====
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("播放历史")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.primary)
                        Spacer()
                        NavigationLink { HistoryView() } label: {
                            HStack(spacing: 2) {
                                Text("查看更多")
                                Image(systemName: "chevron.right").font(.system(size: 10))
                            }
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if history.items.isEmpty {
                        Text("还没有观看记录，去首页挑一部吧")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 18)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(history.items.prefix(10)) { h in
                                    NavigationLink {
                                        DetailView(vodId: h.vodId, title: h.title)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            PosterImage(urlString: h.pic, placeholderText: h.title)
                                                .frame(width: 130, height: 74)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                                .overlay(alignment: .bottomTrailing) {
                                                    Text(h.epName)
                                                        .font(.system(size: 10))
                                                        .padding(.horizontal, 4).padding(.vertical, 1)
                                                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                                                        .foregroundColor(.white)
                                                        .padding(3)
                                                }
                                            Text(h.title)
                                                .font(.system(size: 12))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                                .frame(width: 130, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                // ===== 常用功能卡 =====
                VStack(alignment: .leading, spacing: 14) {
                    Text("常用功能")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.primary)
                    HStack(spacing: 0) {
                        funcTile("我的收藏", icon: "star.fill") { AnyView(FavoritesView()) }
                        funcTile("我的下载", icon: "arrow.down.circle") { AnyView(DownloadView()) }
                        funcTile("设置", icon: "gearshape.fill") { AnyView(SettingView()) }
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { history.reloadIfNeeded() }
    }

    // 常用功能三宫格图标
    private func funcTile(_ title: String, icon: String, dest: @escaping () -> AnyView) -> some View {
        NavigationLink { dest() } label: {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 24))
                    .foregroundColor(.red)
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}
