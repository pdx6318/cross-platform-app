import SwiftUI

/// 主控页 v2：简洁操作面板（登录弹窗 + 链接输入/粘贴 + 自动下单），京东页面后台执行不占屏
struct MasterView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var inputText: String = ""
    @State private var showLogin: Bool = false
    @State private var showClipboardAlert: Bool = false
    @State private var masterEngine: JDAccountEngine?
    @State private var eventPublisher = NotificationCenter.default
        .publisher(for: .masterOrderSuccess)

    var body: some View {
        Form {
            // 登录区
            Section("主账号") {
                HStack {
                    Image(systemName: loginIconName)
                        .foregroundColor(.orange)
                    Text(masterEngine?.status ?? "初始化...")
                        .font(.footnote)
                    Spacer()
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

            // 商品区
            Section("商品下单") {
                HStack {
                    TextField("粘贴京东商品链接或直接输入SKU", text: $inputText)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("粘贴") {
                        inputText = UIPasteboard.general.string ?? ""
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    orderFromInput()
                } label: {
                    Label("识别并主账号下单", systemImage: "cart.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(resolvedSKU == nil)

                if let sku = resolvedSKU {
                    Label("已识别 SKU: \(sku)", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundColor(.green)
                }
            }

            // 跟随区
            Section("跟随账号") {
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
                Button {
                    model.fireFollowers()
                } label: {
                    Label("全部跟随下单", systemImage: "bolt.horizontal.circle")
                }
            }

            // 状态区
            Section("状态") {
                Text(model.lastEvent)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section {
                Text("下单使用账号默认收货地址与默认支付方式（结算页提交后需尽快在京东收银台完成付款）。剪贴板检测到京东商品链接时也会自动弹窗询问。")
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
        .alert("剪贴板检测到京东商品", isPresented: $showClipboardAlert) {
            Button("主账号自动下单") {
                model.clipboard.confirmSheet = false
                if let sku = model.clipboard.detectedSKU {
                    model.masterAutoOrder(skuID: sku)
                }
            }
            Button("仅设为默认商品") {
                model.clipboard.confirmSheet = false
                if let sku = model.clipboard.detectedSKU {
                    var cfg = model.config
                    cfg.skuID = sku
                    model.updateConfig(cfg)
                }
            }
            Button("取消", role: .cancel) {
                model.clipboard.confirmSheet = false
            }
        } message: {
            Text("SKU: \(model.clipboard.detectedSKU ?? "")\n确认后主账号将自动打开该商品并提交订单（跟随账号可点「全部跟随下单」一起买）。")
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

    /// 从输入框解析 SKU：支持纯数字 SKU 或京东商品链接
    private var resolvedSKU: String? {
        ClipboardWatcher.extractSKU(from: inputText)
    }

    private func orderFromInput() {
        guard let sku = resolvedSKU else { return }
        model.masterAutoOrder(skuID: sku)
    }
}
