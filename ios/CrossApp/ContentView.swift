import SwiftUI
import UIKit

struct ContentView: View {
    @State private var urlText = ""
    @State private var intervalText = "30"
    @State private var countText = "3"
    @State private var startNow = true
    @State private var startDate = Date().addingTimeInterval(120)
    @State private var showCopied = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let probe = BackgroundProbe.shared
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header()

                    Divider()

                    statusCard(probe)
                    configCard(probe)
                    actionButtons(probe)

                    Divider()

                    logSection(title: "访问日志（[RUN] 定时 / [MANUAL] 手动）",
                               lines: probe.recentLines(tags: ["RUN", "MANUAL"], limit: 20))
                    logSection(title: "启动 / 配置 / 错误",
                               lines: probe.recentLines(tags: ["BOOT", "LIFE", "ERR"], limit: 12))

                    Divider()

                    Text("说明：本包已移除定位、音频、心跳与通知，仅在你设定的时间点按频率访问网页共 N 次。上划关闭后重开，看访问日志在计划时间段有没有 [RUN] 记录，以及 [BOOT] 的 PID 与空白判定。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
        }
        .onAppear {
            let p = BackgroundProbe.shared
            urlText = p.targetURLString
            intervalText = "\(p.intervalSeconds)"
            countText = "\(p.totalCount)"
            if let s = p.startAt { startDate = s }
        }
    }

    private func header() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("自定时访问网页")
                .font(.title2.bold())
            Text("设定开始时间 · 访问频率 · 访问次数 · 清晰日志")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func statusCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("当前时间", probe.timeString(Date()))
            row("进程", "\(probe.isBackgroundActive ? "后台" : "前台") · PID \(probe.pid) · 启动 #\(probe.launchCount)")
            row("空白判定", probe.lastGapDescription)
            row("任务状态", probe.state.rawValue)
            row("进度", "\(probe.completedCount) / \(probe.totalCount) 次 · 成功 \(probe.successCount) 失败 \(probe.failCount)")
            row("下次触发", probe.nextRunAt.map { probe.timeString($0) } ?? "—")
            row("最近结果", probe.lastRunResult)
            row("请求网址", probe.targetURLString)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func configCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("目标网址").font(.caption).foregroundStyle(.secondary)
                TextField("https://6.16huixuan.com/", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("访问频率（每多少秒一次）").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("30", text: $intervalText)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .frame(width: 80)
                    Text("秒").font(.caption).foregroundStyle(.secondary)
                    ForEach([10, 30, 60, 300], id: \.self) { v in
                        Button("\(v)s") { intervalText = "\(v)" }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("总访问次数").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("3", text: $countText)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .frame(width: 80)
                    Text("次").font(.caption).foregroundStyle(.secondary)
                    ForEach([1, 3, 5, 10], id: \.self) { v in
                        Button("\(v)") { countText = "\(v)" }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("立即开始（不勾选则按设定时间开始）", isOn: $startNow)
                    .font(.caption)
                if !startNow {
                    DatePicker("开始时间", selection: $startDate, displayedComponents: .hourAndMinute)
                        .font(.caption)
                }
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func actionButtons(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("启动定时") {
                    probe.targetURLString = urlText
                    probe.startSchedule(
                        startAt: startNow ? nil : startDate,
                        interval: Int(intervalText) ?? 30,
                        count: Int(countText) ?? 3
                    )
                }
                Button("停止") { probe.stopSchedule() }
                Button("立即访问一次") { probe.runOnceManually() }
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
        if line.contains("[ERR]") || line.contains("失败") || line.contains("已被终止重启") { return .red }
        if line.contains("[MANUAL]") { return .orange }
        if line.contains("[RUN]") { return .green }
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
