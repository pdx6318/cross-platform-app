import SwiftUI

struct ContentView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let probe = BackgroundProbe.shared
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("后台保活探测")
                        .font(.title2.bold())
                    Text("静音音频 + 持续定位 + 后台任务 + 每 15 秒心跳通知")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider()

                    row("当前时间", probe.timeString(Date()))
                    row("最近心跳", probe.timeString(probe.lastHeartbeat))
                    row("心跳次数", "\(probe.heartbeatCount)")
                    row("启动次数", "\(probe.launchCount)")
                    row("当前状态", probe.isBackgroundActive ? "后台" : "前台")
                    row("最近日志", probe.lastLine)

                    Divider()

                    Text("测试方法：允许通知与「始终定位」，然后上划关闭 App。等待 1～2 分钟，看通知是否继续弹出；再打开 App，若「最近心跳」停留在划掉前的时间，说明进程已被系统终止。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button("请求通知权限") { probe.requestNotificationAuthorization() }
                        Button("发一条测试通知") { probe.sendTestNotification() }
                    }
                    .buttonStyle(.borderedProminent)

                    Divider()

                    Text("心跳日志（最近 8 条）").font(.headline)
                    ForEach(probe.recentLines(), id: \.self) { line in
                        Text(line).font(.caption2).monospaced()
                    }
                }
                .padding()
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
        }
    }
}
