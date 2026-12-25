import SwiftUI
import UIKit

struct ContentView: View {
    @State private var urlText = ""
    @State private var planHour = 12
    @State private var planMinute = 0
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

                    logSection(title: "访问日志（[TASK] 自动 / [MANUAL] 手动 / [PLAN] 计划）",
                               lines: probe.recentLines(tags: ["TASK", "MANUAL", "PLAN"], limit: 14))
                    logSection(title: "心跳日志（每 15 秒）",
                               lines: probe.recentLines(tags: ["HEART"], limit: 6))
                    logSection(title: "启动 / 生命周期 / 错误",
                               lines: probe.recentLines(tags: ["BOOT", "LIFE", "ERR"], limit: 10))

                    Divider()

                    Text("验证方法：① 填你要访问的目标网址并保存；② 设一个计划访问时间（或到点自己点「手动访问一次」）；③ 上划关闭本 App；④ 到点后重开，看「访问日志」里那个时间点有没有 [PLAN]/[MANUAL] 记录，并看 [BOOT] 的「距上次心跳」空白判定。若空白期无日志，说明进程已被系统终止。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
        }
        .onAppear {
            urlText = BackgroundProbe.shared.targetURLString
            if let p = BackgroundProbe.shared.planTime {
                planHour = p.hour
                planMinute = p.minute
            }
        }
    }

    private func header(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("后台定时访问 · 日志探测")
                .font(.title2.bold())
            Text("静音音频 + 持续定位 + 后台任务 | 每 15 秒心跳 + 每 \(Int(probe.taskInterval)) 秒自动访问")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func statusCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("当前时间", probe.timeString(Date()))
            row("进程", "\(probe.isBackgroundActive ? "后台" : "前台") · PID \(probe.pid) · 启动 #\(probe.launchCount)")
            row("空白判定", probe.lastGapDescription)
            row("请求网址", probe.targetURLString)
            row("最近心跳", "\(probe.timeString(probe.lastHeartbeat)) · 共 \(probe.heartbeatCount) 次")
            row("访问统计", "共 \(probe.taskCount) 次 · 成功 \(probe.taskSuccessCount) · 失败 \(probe.taskFailCount)")
            row("最近结果", probe.lastTaskResult)
            if let plan = probe.planTime {
                row("计划访问", String(format: "%02d:%02d（每天，需进程存活）", plan.hour, plan.minute))
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func controls(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("目标网址").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("https://www.baidu.com", text: $urlText)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    Button("保存") { probe.targetURLString = urlText }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("计划访问时间（到点自动访问一次，日志 [PLAN]）")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Picker("时", selection: $planHour) {
                        ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text(":").foregroundStyle(.secondary)
                    Picker("分", selection: $planMinute) {
                        ForEach(0..<60, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Button("设定") { probe.setPlan(hour: planHour, minute: planMinute) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if probe.planTime != nil {
                        Button("取消", role: .destructive) { probe.clearPlan() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("手动访问一次 [MANUAL]") { probe.manualAccess() }
                Button("通知权限") { probe.requestNotificationAuthorization() }
                Button("测试通知") { probe.sendTestNotification() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            HStack(spacing: 8) {
                Text("自动间隔").font(.caption).foregroundStyle(.secondary)
                Picker("自动间隔", selection: Binding(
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

    private func logSection(title: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            if lines.isEmpty {
                Text("（暂无记录）").font(.caption2).foregroundStyle(.tertiary)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption2.monospaced())
                        .foregroundStyle(color(for: line))
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func color(for line: String) -> Color {
        if line.contains("[ERR]") || line.contains("失败") || line.contains("进程已终止") || line.contains("已被终止重启") { return .red }
        if line.contains("[MANUAL]") || line.contains("[PLAN]") { return .orange }
        if line.contains("[TASK]") { return .green }
        if line.contains("[HEART]") { return .blue }
        return .secondary
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary).frame(width: 86, alignment: .leading)
            Spacer()
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .font(.caption)
    }
}
