import SwiftUI
import UIKit

struct ContentView: View {
    @State private var showCopied = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let probe = BackgroundProbe.shared
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(probe)

                    Divider()

                    statusCard(probe)
                    controls(probe)

                    Divider()

                    logSection(title: "网络任务日志（GET https://www.baidu.com）",
                               lines: probe.recentLines(tag: "TASK", limit: 10),
                               tag: "TASK")
                    logSection(title: "心跳日志（每 15 秒）",
                               lines: probe.recentLines(tag: "HEART", limit: 6),
                               tag: "HEART")
                    logSection(title: "启动 / 生命周期 / 错误",
                               lines: probe.recentLines(tags: ["BOOT", "LIFE", "ERR"], limit: 8),
                               tag: nil)

                    Divider()

                    Text("测试步骤：允许通知与「始终定位」→ 前台等 1 分钟确认 [TASK] 成功 → 上划关闭 App → 等 1～2 分钟看是否继续收到 [TASK] 通知 → 重开看「网络任务日志」时间是否推进、PID 是否变化。PID 不变说明进程没被杀，PID 变化说明被系统重启过。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
        }
    }

    private func header(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("后台保活探测 · 定时访问百度")
                .font(.title2.bold())
            Text("静音音频 + 持续定位 + 后台任务 | 每 15 秒心跳 + 每 \(Int(probe.taskInterval)) 秒访问百度")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func statusCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("当前时间", probe.timeString(Date()))
            row("进程状态", "\(probe.isBackgroundActive ? "后台" : "前台") · PID \(probe.pid) · 启动 #\(probe.launchCount)")
            row("最近心跳", "\(probe.timeString(probe.lastHeartbeat)) · 共 \(probe.heartbeatCount) 次")
            row("网络任务", "共 \(probe.taskCount) 次 · 成功 \(probe.taskSuccessCount) · 失败 \(probe.taskFailCount)")
            row("最近结果", probe.lastTaskResult)
            row("最近任务时间", probe.lastTaskAt.map { probe.timeString($0) } ?? "尚未执行")
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func controls(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("访问间隔").font(.caption).foregroundStyle(.secondary)
                Picker("访问间隔", selection: Binding(
                    get: { Int(probe.taskInterval) },
                    set: { probe.taskInterval = TimeInterval($0) }
                )) {
                    Text("15 秒").tag(15)
                    Text("30 秒").tag(30)
                    Text("60 秒").tag(60)
                }
                .pickerStyle(.segmented)
            }

            HStack(spacing: 8) {
                Button("立即访问百度") { probe.runTaskNow() }
                Button("通知权限") { probe.requestNotificationAuthorization() }
                Button("测试通知") { probe.sendTestNotification() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            HStack(spacing: 8) {
                Button("复制完整日志") {
                    UIPasteboard.general.string = probe.fullLogText()
                    showCopied = true
                }
                Button("清空日志", role: .destructive) { probe.clearLog() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if showCopied {
                Text("已复制到剪贴板").font(.caption2).foregroundStyle(.green)
            }
        }
    }

    private func logSection(title: String, lines: [String], tag: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if lines.isEmpty {
                Text("（暂无记录）").font(.caption2).foregroundStyle(.tertiary)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption2.monospaced())
                        .foregroundStyle(color(for: line, tag: tag))
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func color(for line: String, tag: String?) -> Color {
        if line.contains("[ERR]") || line.contains("失败") { return .red }
        if tag == "TASK" || line.contains("[TASK]") { return .green }
        if tag == "HEART" || line.contains("[HEART]") { return .blue }
        return .secondary
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Spacer()
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .font(.caption)
    }
}
