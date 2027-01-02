import SwiftUI

/// 设置页：商品 SKU 与下单参数
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var skuID: String = ""
    @State private var showSaved = false

    var body: some View {
        Form {
            Section("商品") {
                HStack {
                    TextField("京东 SKU ID（商品链接里的数字）", text: $skuID)
                        .keyboardType(.numberPad)
                    if let url = URL(string: "https://item.m.jd.com/product/\(skuID).html"), !skuID.isEmpty {
                        Link(destination: url) {
                            Image(systemName: "safari")
                        }
                    }
                }
            }
            Section {
                Button("保存") {
                    var cfg = model.config
                    cfg.skuID = skuID.trimmingCharacters(in: .whitespaces)
                    model.updateConfig(cfg)
                    showSaved = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        showSaved = false
                    }
                }
            } footer: {
                Text("示例：https://item.jd.com/100012043978.html 的 SKU 为 100012043978。修改后从账号跟随下单会打开该商品页。")
            }
            if showSaved {
                Section {
                    Label("已保存", systemImage: "checkmark.circle")
                        .foregroundColor(.green)
                }
            }
            Section("当前配置") {
                HStack {
                    Text("SKU"); Spacer()
                    Text(model.config.skuID).foregroundColor(.secondary)
                }
                HStack {
                    Text("主账号"); Spacer()
                    Text(model.store.master?.name ?? "未设置").foregroundColor(.secondary)
                }
                HStack {
                    Text("跟随账号数"); Spacer()
                    Text("\(model.store.followers.count)").foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("设置")
        .onAppear {
            skuID = model.config.skuID
        }
    }
}
