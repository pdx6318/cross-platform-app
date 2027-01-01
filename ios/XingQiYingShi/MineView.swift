import SwiftUI

// 我的页：观看历史 / 我的下载（安卓同款）+ 设置入口（深色/无痕/青少年/启动密码/播放下载/缓存管理）
struct MineView: View {
    @AppStorage("teenMode") private var teenMode = false

    var body: some View {
        Form {
            Section {
                NavigationLink { HistoryView() } label: {
                    Label("观看历史", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 15))
                }
                NavigationLink { DownloadView() } label: {
                    Label("我的下载", systemImage: "arrow.down.circle")
                        .font(.system(size: 15))
                }
            } header: {
                Text("常用功能")
            }
            Section {
                NavigationLink { SettingView() } label: {
                    Label("设置", systemImage: "gearshape.fill")
                        .font(.system(size: 15))
                }
            } header: {
                Text("更多")
            }
            if teenMode {
                Section {
                    Text("青少年模式已开启：敏感栏目已隐藏")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("我的")
    }
}
