import Foundation
import SwiftUI
import WebKit

// MARK: - 账号模型
struct Account: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var isMaster: Bool

    init(id: UUID = UUID(), name: String, isMaster: Bool = false) {
        self.id = id
        self.name = name
        self.isMaster = isMaster
    }
}

// MARK: - 下单配置（持久化到 UserDefaults）
struct OrderConfig: Codable {
    var skuID: String = "100012043978"
    var successPatterns: [String] = ["success", "getOrderSuccess"]
    var loginURL: String = "https://plogin.m.jd.com/login/login"

    static let key = "jd_multibuy_config"

    static func load() -> OrderConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let cfg = try? JSONDecoder().decode(OrderConfig.self, from: data) else {
            return OrderConfig()
        }
        return cfg
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

// MARK: - 账号数据存储（iOS 17+ 按账号隔离持久化；iOS 15/16 回退共享会话）
enum AccountDataStores {
    static let isolatedAvailable: Bool = {
        if #available(iOS 17.0, *) { return true }
        return false
    }()

    static func store(for account: Account) -> WKWebsiteDataStore {
        if #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: account.id)
        }
        return .default()
    }

    static func removeData(for account: Account) {
        if #available(iOS 17.0, *) {
            let store = WKWebsiteDataStore(forIdentifier: account.id)
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                             modifiedSince: Date.distantPast) {}
        }
    }
}

// MARK: - 账号仓库（持久化）
final class AccountStore: ObservableObject {
    @Published var accounts: [Account] {
        didSet { persist() }
    }

    static let key = "jd_multibuy_accounts"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([Account].self, from: data),
           !list.isEmpty, list.contains(where: { $0.isMaster }) {
            accounts = list
        } else {
            // 默认 1 主 2 从
            accounts = [
                Account(name: "主账号", isMaster: true),
                Account(name: "跟随1"),
                Account(name: "跟随2")
            ]
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    var master: Account? { accounts.first(where: { $0.isMaster }) }
    var followers: [Account] { accounts.filter { !$0.isMaster } }

    func addFollower() {
        accounts.append(Account(name: "跟随\(followers.count + 1)"))
    }

    func delete(_ account: Account) {
        guard !account.isMaster else { return }
        accounts.removeAll { $0.id == account.id }
        // 清除该账号的持久化 Cookie 数据
        AccountDataStores.removeData(for: account)
    }
}

// MARK: - 全局模型：账号 + 引擎 + 联动广播
final class AppModel: ObservableObject {
    let store = AccountStore()
    @Published var config: OrderConfig
    @Published var lastEvent: String = "待机"
    @Published var followerResults: [UUID: String] = [:]

    private var engines: [UUID: JDAccountEngine] = [:]
    private var lastFireTime: Date = .distantPast
    private let fireCooldown: TimeInterval = 8   // 成功页冷却，防重复触发

    init() {
        config = OrderConfig.load()
    }

    func engine(for account: Account) -> JDAccountEngine {
        if let e = engines[account.id] { return e }
        let e = JDAccountEngine(account: account, config: config)
        engines[account.id] = e
        return e
    }

    func updateConfig(_ cfg: OrderConfig) {
        config = cfg
        cfg.save()
        for (_, engine) in engines { engine.config = cfg }
    }

    /// 主账号下单成功回调（引擎内检测到成功页时调用）
    func onMasterOrderSuccess() {
        let now = Date()
        guard now.timeIntervalSince(lastFireTime) > fireCooldown else { return }
        lastFireTime = now
        lastEvent = "主账号下单成功 → 触发 \(store.followers.count) 个跟随账号"
        fireFollowers()
    }

    /// 手动触发全部跟随账号下单
    func fireFollowers() {
        followerResults = [:]
        for account in store.followers {
            let engine = engine(for: account)
            engine.onResult = { [weak self] account, message in
                DispatchQueue.main.async {
                    self?.followerResults[account.id] = message
                }
            }
            engine.triggerOrder()
        }
        if store.followers.isEmpty {
            lastEvent = "没有跟随账号，请先在「跟随账号」页添加"
        }
    }
}
