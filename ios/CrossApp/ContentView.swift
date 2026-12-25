import SwiftUI
import UIKit
import NetworkExtension

struct ContentView: View {
    @State private var urlText = "https://www.baidu.com"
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
                    configCard()
                    actionButtons(probe)
                    Divider()
                    logSection(title: "扩展定时访问日志（[DNS] 划掉主 App 后由此写入）",
                               lines: probe.recentLines(tags: ["DNS"], limit: 24))
                    logSection(title: "主 App / 扩展生命周期与错误",
                               lines: probe.recentLines(tags: ["BOOT", "LIFE", "SHARE", "MANUAL", "ERR"], limit: 16))
                    Divider()
                    Text("定时访问运行在独立 DNS 代理扩展进程中，不占用 VPN 隧道，可与常开 VPN 并存（要求非 Always-On VPN、且常开 VPN 未同时占用 DNS 代理）。不耗定位/音频/通知；启用后「设置 → VPN 与设备管理 → DNS 代理」可见本扩展。划掉本 App 后到期仍由扩展执行，重开可见 [DNS] 记录。")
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
            Text("划掉后台定时访问测试")
                .font(.title2.bold())
            Text("DNS 代理扩展 · 不占 VPN 通道 · 共享日志")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func statusCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("当前时间", probe.timeString(Date()))
            row("后台常驻", probe.statusText())
            row("共享目录", probe.groupAvailable ? "可用" : "不可用（全能签需勾选 App Group）")
            row("主 App", "PID \(probe.pid) · 启动 #\(probe.launchCount)")
            row("空白判定", probe.lastGapDescription)
            row("请求网址", probe.targetURLString)
            if !probe.proxyError.isEmpty {
                Text(probe.proxyError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func configCard() -> some View {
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
                        .frame(width: 76)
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
                        .frame(width: 76)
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
                Button("保存并启用后台常驻") {
                    probe.applyAndStart(
                        url: urlText,
                        interval: Int(intervalText) ?? 30,
                        count: Int(countText) ?? 3,
                        startAt: startNow ? nil : startDate
                    )
                }
                Button("停止") { probe.stopProxy() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            HStack(spacing: 8) {
                Button("手动访问一次") { probe.runOnceManually() }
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
        if line.contains("[ERR]") || line.contains("失败") { return .red }
        if line.contains("[DNS]") { return .green }
        if line.contains("[MANUAL]") { return .orange }
        if line.contains("[BOOT]") || line.contains("[SHARE]") { return .blue }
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
