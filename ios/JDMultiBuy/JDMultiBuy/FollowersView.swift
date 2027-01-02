import SwiftUI

/// 跟随账号管理：列表 + 登录 + 手动单账号跟随
struct FollowersView: View {
    @EnvironmentObject var model: AppModel
    @State private var loginAccount: Account?

    var body: some View {
        List {
            Section("跟随账号（\(model.store.followers.count)）") {
                ForEach(model.store.followers) { account in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                                .font(.body.bold())
                            Text(model.followerResults[account.id] ?? "Cookie 已持久化，无需重复登录")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("登录") { loginAccount = account }
                            .buttonStyle(.bordered)
                        Button("跟单") {
                            let engine = model.engine(for: account)
                            engine.onResult = { acc, msg in
                                DispatchQueue.main.async {
                                    model.followerResults[acc.id] = msg
                                }
                            }
                            engine.triggerOrder()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .onDelete { indexSet in
                    for idx in indexSet {
                        let account = model.store.followers[idx]
                        model.store.delete(account)
                    }
                }
            }
            Section {
                Button {
                    model.store.addFollower()
                } label: {
                    Label("添加跟随账号", systemImage: "plus.circle")
                }
                Button {
                    model.fireFollowers()
                } label: {
                    Label("全部跟随下单", systemImage: "bolt.horizontal.circle")
                }
            } footer: {
                Text("每个账号会话独立隔离。新账号先点「登录」完成京东登录，Cookie 自动持久化，之后跟单无需再登录。" + (AccountDataStores.isolatedAvailable ? "" : " 注意：iOS 17 以下系统暂不支持多账号隔离，将共用同一登录态，建议升级系统或减少跟随账号。"))
            }
        }
        .navigationTitle("跟随账号")
        .sheet(item: $loginAccount) { account in
            NavigationView {
                WebViewBox(engine: model.engine(for: account), autoLogin: true)
                    .navigationTitle("登录 · \(account.name)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { loginAccount = nil }
                        }
                    }
            }
        }
    }
}
