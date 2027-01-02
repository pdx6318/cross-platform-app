import SwiftUI

/// 主控页 v3：面板化（登录弹窗显示用户名 / 链接粘贴识别含短链 / 数量与单数 / 付款模式 / 停止按钮）
struct MasterView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var inputText: String = ""
    @State private var showLogin: Bool = false
    @State private var showClipboardAlert: Bool = false
    @State private var copied: Bool = false
    @State private var verifyAccount: Account?      // 待人工过风控验证的账号
    @State private var masterEngine: JDAccountEngine?
    @State private var eventPublisher = NotificationCenter.default
        .publisher(for: .masterOrderSuccess)

    var body: some View {
        Form {
            // 主账号区
            Section("主账号") {
                HStack {
                    Image(systemName: loginIconName)
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(masterEngine?.status ?? "初始化...")
                            .font(.footnote)
                        if let name = masterEngine?.username, !name.isEmpty {
                            Text(name)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    if (masterEngine?.status ?? "").contains("验证") {
                        Button("验证") { verifyAccount = model.store.master }
                            .buttonStyle(.borderedProminent)
                    }
                    Button {
                        masterEngine?.openLogin()
                        showLogin = true
                    } label: {
                        Label("登录", systemImage: "person.crop.circle.badge.plus")
                            .font(.footnote.bold())
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            // 商品识别区
            Section("商品（支持 3.cn / u.jd.com 短链、商品直链、纯数字 SKU）") {
                HStack {
                    TextField("粘贴商品链接或分享文案，或直接输入SKU", text: $inputText)
                        .font(.footnote)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("粘贴") {
                        inputText = UIPasteboard.general.string ?? ""
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    model.autoOrderFromText(inputText)
                } label: {
                    Label("识别并自动下单", systemImage: "cart.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!inputRecognizable)

                if inputRecognizable {
                    Label("已识别，可下单", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundColor(.green)
                }
            }

            // 下单参数区
            Section("下单参数") {
                Picker("下单模式", selection: $model.config.useAPIMode) {
                    Text("API直连(推荐)").tag(true)
                    Text("页面模拟").tag(false)
                }
                .pickerStyle(.menu)
                .onChange(of: model.config.useAPIMode) { _ in saveConfig() }
                Stepper("每单数量：\(model.config.quantity) 件", value: $model.config.quantity, in: 1...99)
                    .onChange(of: model.config.quantity) { _ in saveConfig() }
                Stepper("提交单数：\(model.config.targetOrders) 单", value: $model.config.targetOrders, in: 1...50)
                    .onChange(of: model.config.targetOrders) { _ in saveConfig() }
                Picker("付款方式", selection: $model.config.autoOpenCashier) {
                    Text("仅提交不付款").tag(false)
                    Text("提交后停留收银台").tag(true)
                }
                .pickerStyle(.menu)
                .onChange(of: model.config.autoOpenCashier) { _ in saveConfig() }
                HStack {
                    Button {
                        model.startCampaign(skuID: model.config.skuID)
                    } label: {
                        Label("按默认商品开抢", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button(role: .destructive) {
                        model.stopAll()
                    } label: {
                        Label("停止下单", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }

            // 跟随区
            Section("跟随账号（\(model.store.followers.count)）") {
                HStack {
                    ForEach(model.store.followers) { f in
                        let msg = model.followerResults[f.id] ?? "监听中"
                        Text("\(f.name): \(msg)")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color(.systemGray6))
                            .cornerRadius(6)
                    }
                }
                // 触发风控验证的账号：逐个打开过滑块，过验后自动继续下单
                let needVerify = model.store.followers.filter {
                    model.engine(for: $0).status.contains("验证")
                }
                ForEach(needVerify) { acc in
                    Button {
                        verifyAccount = acc
                    } label: {
                        Label("去验证：\(acc.name)（滑块验证后自动继续）", systemImage: "hand.draw")
                            .font(.footnote)
                    }
                }
            }

            // 状态与诊断日志区
            Section("状态") {
                Text(model.lastEvent)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section {
                ForEach(model.logs.prefix(15), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                }
                if model.logs.isEmpty {
                    Text("暂无日志。下单过程中的每一步（登录预检/页面按钮/接口返回）都会记录在这里，失败时点「复制全部日志」发给开发者即可精确定位。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Button {
                    UIPasteboard.general.string = model.logs.joined(separator: "\n")
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Label(copied ? "已复制" : "复制全部日志", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                }
            } header: {
                Text("诊断日志（最近 15 条 / 共 \(model.logs.count) 条）")
            }

            Section {
                Text("· 下单使用账号默认收货地址；结算页会尝试注入数量，若京东 H5 不支持则按 1 件提交。\n· 同设备多账号并发容易触发京东风控验证（risk_handler 页面）：出现「验证」按钮时逐个打开完成滑块，过验后自动继续下单；账号已错峰 1.5 秒启动降低风控概率。\n· 「仅提交不付款」：订单生成后立即离开收银台，之后去京东 App 付款。\n· 「提交后停留收银台」：点「登录」弹窗即可看到收银台并人工输入支付密码（App 不存储、不代输支付密码）。\n· 无库存/未开抢/需预约的商品会自动提示并停止。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("主控")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if masterEngine == nil, let master = model.store.master {
                masterEngine = model.engine(for: master)
            }
        }
        .onReceive(eventPublisher) { _ in
            model.onMasterOrderSuccess()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                model.clipboard.start()
            } else {
                model.clipboard.stop()
            }
        }
        .onReceive(model.clipboard.$confirmSheet) { v in
            showClipboardAlert = v
        }
        .sheet(isPresented: $showLogin) {
            NavigationView {
                WebViewBox(engine: masterEngine ?? fallbackEngine, autoLogin: false)
                    .navigationTitle("主账号登录")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showLogin = false }
                        }
                    }
            }
        }
        .sheet(item: $verifyAccount) { acc in
            NavigationView {
                WebViewBox(engine: model.engine(for: acc), autoLogin: false)
                    .navigationTitle("\(acc.name) 风控验证")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { verifyAccount = nil }
                        }
                    }
            }
        }
        .alert("剪贴板检测到京东商品", isPresented: $showClipboardAlert) {
            Button("自动下单") {
                model.clipboard.confirmSheet = false
                if let detected = model.clipboard.detectedSKU {
                    model.autoOrderFromText(detected)
                }
            }
            Button("仅设为默认商品") {
                model.clipboard.confirmSheet = false
                if let detected = model.clipboard.detectedSKU {
                    if let sku = ClipboardWatcher.extractSKU(from: detected) {
                        var cfg = model.config
                        cfg.skuID = sku
                        model.updateConfig(cfg)
                    }
                }
            }
            Button("取消", role: .cancel) {
                model.clipboard.confirmSheet = false
            }
        } message: {
            Text("\(model.clipboard.detectedSKU ?? "")\n确认后主账号与跟随账号将按下方参数自动下单。")
        }
    }

    private var fallbackEngine: JDAccountEngine {
        let master = model.store.master ?? Account(name: "主账号", isMaster: true)
        return model.engine(for: master)
    }

    private var loginIconName: String {
        let s = masterEngine?.status ?? ""
        if s.contains("已登录") { return "checkmark.seal" }
        if s.contains("✅") { return "checkmark.circle" }
        return "antenna.rtl"
    }

    private var inputRecognizable: Bool {
        ClipboardWatcher.extractSKU(from: inputText) != nil
            || ShortLinkFinder.findShortLink(in: inputText) != nil
    }

    private func saveConfig() {
        model.updateConfig(model.config)
    }
}
