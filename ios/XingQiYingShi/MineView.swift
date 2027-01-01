import SwiftUI

// 我的页：播放历史横滑卡 + 常用功能 + 设置全部平铺成按钮（对齐安卓：设置项直接摆在我的页上，不用再进二级菜单）
struct MineView: View {
    @StateObject private var history = HistoryStore.shared
    @AppStorage("colorSchemeSetting") private var colorSchemeSetting = "system"   // system / light / dark
    @AppStorage("incognito") private var incognito = false
    @AppStorage("teenMode") private var teenMode = false
    @AppStorage("launchPass") private var launchPass = ""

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
                                        DetailView(vodId: h.vodId, title: h.title,
                                                   resumeEpName: h.epName,
                                                   resumeSeconds: h.progressSeconds)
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
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))

                // ===== 设置卡（原设置页全部平铺在这里） =====
                VStack(alignment: .leading, spacing: 0) {
                    Text("设置")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.bottom, 6)

                    setRow("深色模式", sub: schemeText, icon: "moon.circle.fill") {
                        AnyView(DarkModeView())
                    }
                    rowDivider()
                    // 无痕模式：开关直接摆在这一行
                    HStack(spacing: 12) {
                        Image(systemName: "eye.slash.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.red)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("无痕模式").font(.system(size: 15)).foregroundColor(.primary)
                            Text("默认关闭，开启后关闭APP还你一身清白")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: $incognito)
                            .labelsHidden()
                            .tint(.red)
                    }
                    .padding(.vertical, 8)
                    rowDivider()
                    setRow("青少年模式", sub: teenMode ? "已开启，未成年请勿关闭。" : "默认开启，未成年请勿关闭。",
                           icon: "figure.and.child.holdinghands") {
                        AnyView(TeenModeView())
                    }
                    rowDivider()
                    setRow("启动密码", sub: launchPass.isEmpty ? "设置启动和后台返回密码" : "已设置启动和后台返回密码",
                           icon: "lock.circle.fill") {
                        AnyView(LaunchPassView())
                    }
                    rowDivider()
                    setRow("播放下载", sub: "调整播放和下载选项", icon: "arrow.down.circle.fill") {
                        AnyView(PlayDownloadView())
                    }
                    rowDivider()
                    setRow("缓存管理", sub: "清理本机缓存，释放空间", icon: "trash.circle.fill") {
                        AnyView(CacheManageView())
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

    private var schemeText: String {
        switch colorSchemeSetting {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    private func rowDivider() -> some View {
        Divider().padding(.leading, 38)
    }

    // 设置按钮行：图标 + 标题/副文案 + 右箭头，点击进入对应子页
    private func setRow(_ title: String, sub: String, icon: String, dest: @escaping () -> AnyView) -> some View {
        NavigationLink { dest() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .foregroundColor(.red)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15)).foregroundColor(.primary)
                    Text(sub).font(.system(size: 11)).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // 常用功能图标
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
