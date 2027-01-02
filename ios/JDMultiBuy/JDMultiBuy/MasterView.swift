import SwiftUI

/// 主控页：主账号浏览器（人工下单）+ 成功检测联动 + 登录引导 + 剪贴板自动下单
struct MasterView: View {
    @EnvironmentObject var model: AppModel
    @State private var masterEngine: JDAccountEngine?
    @State private var eventPublisher = NotificationCenter.default
        .publisher(for: .masterOrderSuccess)
    @Environment(\.scenePhase) private var scenePhase
    @State private var showClipboardAlert = false

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            if let engine = masterEngine {
                WebViewBox(engine: engine, autoLogin: true)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView("初始化主账号会话...")
                    .frame(maxHeight: .infinity)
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
            // 仅前台监听剪贴板，后台停止省电
            if phase == .active {
                model.clipboard.start()
            } else {
                model.clipboard.stop()
            }
        }
        // 剪贴板检测到京东商品链接
        .onReceive(model.clipboard.$confirmSheet) { v in
            showClipboardAlert = v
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
            Text("SKU: \(model.clipboard.detectedSKU ?? "")\n确认后主账号将自动打开该商品并提交订单（跟随账号可用「手动跟随」一起下单）。")
        }
    }

    private var statusBar: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: model.lastEvent.contains("成功") ? "checkmark.seal" : "antenna.rtl")
                    .foregroundColor(.orange)
                Text(masterEngine?.status == "待机" ? model.lastEvent : (masterEngine?.status ?? model.lastEvent))
                    .font(.footnote)
                    .lineLimit(2)
                Spacer()
                Button {
                    masterEngine?.openLogin()
                } label: {
                    Label("登录", systemImage: "person.crop.circle.badge.plus")
                        .font(.footnote.bold())
                }
                .buttonStyle(.bordered)
            }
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
                Spacer()
                Button {
                    model.fireFollowers()
                } label: {
                    Label("手动跟随", systemImage: "bolt.horizontal")
                        .font(.footnote.bold())
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }
}
