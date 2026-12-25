import SwiftUI
import UIKit
import NetworkExtension

struct ContentView: View {
    @State private var urlText = "https://www.baidu.com"
    @State private var intervalText = "30"
    @State private var countText = "3"
    @State private var startNow = true
    @State private var startDate = Date().addingTimeInterval(120)
    @State private var logEndpointText = ""
    @State private var attachProbeParams = true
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
                    logSection(title: "隧道扩展日志（独立进程写入 · 划掉主 App 后继续）",
                               lines: probe.recentLines(sources: ["Tunnel"], limit: 30))
                    logSection(title: "主 App / 扩展生命周期与错误",
                               lines: probe.recentLines(sources: ["主App"], limit: 24))
                    Divider()
                    Text("定时访问运行在独立 VPN 隧道扩展进程中（上划关闭主 App 后仍由系统托管运行），与圈×的后台日志机制相同：扩展进程直接追加写 App Group 共享目录；若全能签重签未注入 App Group，则自动回退 Keychain 共享与可选 HTTP 上报端点。隧道不配置任何路由与 DNS，不影响正常上网；启用前必须先关闭圈×的 VPN，因为 iOS 只允许一条企业 VPN 隧道。配置经 providerConfiguration + 共享目录 + Keychain 三重下发。目标网址默认附加 __crossapp_probe 参数，便于在目标站访问日志中核对。")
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
            logEndpointText = p.logEndpoint
            attachProbeParams = p.attachProbeParams
            startNow = p.startNow
            if let s = p.startAt { startDate = nextOccurrence(of: Date(timeIntervalSince1970: s)) }
        }
    }

    /// 只取用户选的「时:分」，始终对齐到最近一次到达该时刻（今天未过则今天，已过则明天）
    private func nextOccurrence(of date: Date) -> Date {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return Calendar.current.nextDate(after: Date(), matching: comps, matchingPolicy: .nextTime)
            ?? Date().addingTimeInterval(60)
    }

    private func header() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("划掉后台定时访问测试")
                .font(.title2.bold())
            Text("VPN 隧道扩展 · 共享日志 / Keychain · 探针参数")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Build 9 · AppGroup group.c24165f29e30909e.1~5")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func statusCard(_ probe: BackgroundProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("当前时间", probe.timeString(Date()))
            row("后台常驻", probe.statusText())
            row("日志通道", probe.channelDescription)
            row("主 App", "PID \(probe.pid) · 启动 #\(probe.launchCount)")
            row("空白判定", probe.lastGapDescription)
            row("请求网址", probe.targetURLString)
            if !probe.tunnelError.isEmpty {
                Text(probe.tunnelError)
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

            VStack(alignment: .leading, spacing: 6) {
                Text("日志上报地址（可选，POST JSON，也可 GET 拉回显示）")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("https://your-server.com/probe-log", text: $logEndpointText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Toggle("访问网址时附加 __crossapp_probe 时间戳参数", isOn: $attachProbeParams)
                    .font(.caption)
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
                        startNow: startNow,
                        startAt: startNow ? nil : nextOccurrence(of: startDate),
                        logEndpoint: logEndpointText,
                        attachProbeParams: attachProbeParams
                    )
                }
                Button("停止") { probe.stopTunnel() }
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

            HStack(spacing: 8) {
                Button("拉取远端日志") { probe.refreshRemoteLogs() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("重置 VPN 配置", role: .destructive) { probe.resetTunnelConfig() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                if showCopied {
                    Text("已复制到剪贴板").font(.caption2).foregroundStyle(.green)
                }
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
        if line.contains("[TUNNEL]") { return .green }
        if line.contains("[MANUAL]") { return .orange }
        if line.contains("[REMOTE]") { return .purple }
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
