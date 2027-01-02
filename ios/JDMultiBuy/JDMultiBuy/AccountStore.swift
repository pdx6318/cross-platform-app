import Foundation
import SwiftUI
import UIKit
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
    var quantity: Int = 1              // 每单数量
    var targetOrders: Int = 1          // 提交总单数
    var orderInterval: Double = 2      // 两单之间间隔秒
    var autoOpenCashier: Bool = false  // true=提交后停留收银台(人工付款)；false=仅提交不付款
    var useAPIMode: Bool = true        // true=API直连(借鉴JdBuyer)；false=页面模拟点击；API失败自动回退页面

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

// MARK: - 剪贴板监听：changeCount 轮询（不读内容不触发系统粘贴弹窗）
final class ClipboardWatcher: ObservableObject {
    @Published var detectedSKU: String?
    @Published var confirmSheet: Bool = false
    @Published var enabled: Bool = true

    private var lastChangeCount: Int
    private var timer: Timer?

    init() {
        // 首次启动记住当前计数，避免把启动前剪贴板里的旧链接误报
        lastChangeCount = UIPasteboard.general.changeCount
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard enabled else { return }
        let count = UIPasteboard.general.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        // 仅在剪贴板变化时读取内容（此处会触发一次系统粘贴授权提示）
        let text = UIPasteboard.general.string ?? ""
        let sku = Self.extractSKU(from: text)
        let shortLink = sku == nil ? ShortLinkFinder.findShortLink(in: text) : nil
        if sku != nil || shortLink != nil {
            DispatchQueue.main.async { [weak self] in
                self?.detectedSKU = sku ?? shortLink
                self?.confirmSheet = true
            }
        }
    }

    /// 从文本提取京东商品 SKU：纯数字 SKU、item.jd.com/xxx.html 或 item.m.jd.com/product/xxx.html
    static func extractSKU(from text: String) -> String? {
        guard text.count < 4096 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 纯数字直接视为 SKU
        if trimmed.count >= 6, trimmed.count <= 15, trimmed.allSatisfy(\.isNumber) {
            return trimmed
        }
        let pattern = "(?:item\\.m\\.jd\\.com/product|item\\.jd\\.com)/(\\d{6,})\\.html"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        if let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
           let r = Range(m.range(at: 1), in: text) {
            return String(text[r])
        }
        return nil
    }
}

// MARK: - 全局模型：账号 + 引擎 + 联动广播 + 诊断日志
final class AppModel: ObservableObject {
    let store = AccountStore()
    let clipboard = ClipboardWatcher()
    @Published var config: OrderConfig
    @Published var lastEvent: String = "待机"
    @Published var followerResults: [UUID: String] = [:]
    @Published var logs: [String] = []            // 诊断日志（带时间戳，最新在上，最多 120 条）

    private var engines: [UUID: JDAccountEngine] = [:]
    private var apiClients: [OrderAPIClient] = []
    private var lastFireTime: Date = .distantPast
    private let fireCooldown: TimeInterval = 8   // 成功页冷却，防重复触发

    init() {
        config = OrderConfig.load()
    }

    /// 追加一条诊断日志（线程安全，主线程刷 UI）
    func log(_ message: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let line = "\(fmt.string(from: Date())) \(message)"
        DispatchQueue.main.async { [weak self] in
            self?.logs.insert(line, at: 0)
            if self!.logs.count > 120 { self?.logs.removeLast(self!.logs.count - 120) }
        }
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

    /// 停止所有账号的下单流水线与多单循环
    func stopAll() {
        for (_, engine) in engines {
            engine.stop()
        }
        for client in apiClients {
            client.cancel()
        }
        apiClients = []
        lastEvent = "已手动停止全部下单"
    }

    /// 发起一次完整下单活动（先做登录态预检，再启动）
    func startCampaign(skuID: String, allowAPIFallback: Bool = true) {
        var cfg = config
        cfg.skuID = skuID
        updateConfig(cfg)   // 同步所有引擎配置
        followerResults = [:]
        log("===== 开始下单 SKU \(skuID) ×\(cfg.quantity)件 ×\(cfg.targetOrders)单（\(cfg.useAPIMode ? "API" : "页面")）=====")

        guard let master = store.master else {
            lastEvent = "未找到主账号"
            return
        }
        // 登录态预检：pt_key 缺失则 API/页面两种模式都必然失败，直接拦截
        AccountDataStores.store(for: master).httpCookieStore.getAllCookies { [weak self] cookies in
            DispatchQueue.main.async {
                guard let self else { return }
                let names = Set(cookies.map(\.name))
                if !names.contains("pt_key") {
                    self.lastEvent = "❌ 主账号未登录或登录态已失效（无 pt_key），请先点「登录」重新登录"
                    self.log("预检失败: cookies=\(names.sorted().joined(separator: ","))")
                    return
                }
                self.log("登录态预检通过（pt_key 存在）")
                self.launchCampaign(skuID: skuID, allowAPIFallback: allowAPIFallback)
            }
        }
    }

    /// 预检通过后真正启动（主账号 + 全部跟随账号按配置循环提交）
    private func launchCampaign(skuID: String, allowAPIFallback: Bool) {
        lastEvent = "开始下单 SKU \(skuID)：每单 \(config.quantity) 件 × \(config.targetOrders) 单（\(config.useAPIMode ? "API直连" : "页面模拟")）"

        if config.useAPIMode {
            startAPICampaign(skuID: skuID, fallback: allowAPIFallback)
            return
        }

        let accountsToRun = [store.master].compactMap { $0 } + store.followers
        // 错峰启动：多账号同时请求同一商品页极易触发京东风控关联拦截（risk_handler）
        for (idx, account) in accountsToRun.enumerated() {
            let delay = Double(idx) * 1.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let engine = self.engine(for: account)
                engine.onResult = { [weak self] acc, msg in
                    DispatchQueue.main.async {
                        if acc.isMaster {
                            self?.lastEvent = "主账号: \(msg)"
                        } else {
                            self?.followerResults[acc.id] = msg
                        }
                        self?.log("[\(acc.name)] \(msg)")
                    }
                }
                engine.triggerOrder(skuID: skuID)
            }
        }
    }

    /// API 直连模式：同步每账号 Cookie 到 URLSession 直调京东下单接口（账号间错峰 1.5s）
    private func startAPICampaign(skuID: String, fallback: Bool) {
        let accountsToRun = [store.master].compactMap { $0 } + store.followers
        for (idx, account) in accountsToRun.enumerated() {
            let delay = Double(idx) * 1.5
            AccountDataStores.store(for: account).httpCookieStore.getAllCookies { [weak self] cookies in
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    let client = OrderAPIClient(account: account, cookies: cookies)
                    self.apiClients.append(client)
                    let isMaster = account.isMaster
                    client.onProgress = { [weak self] msg in
                        self?.log("[API:\(account.name)] \(msg)")
                    }
                    client.run(sku: skuID,
                               quantity: self.config.quantity,
                               orders: self.config.targetOrders,
                               interval: self.config.orderInterval,
                               progress: { msg in
                                   DispatchQueue.main.async {
                                       if isMaster { self.lastEvent = "主账号: \(msg)" }
                                       else { self.followerResults[account.id] = msg }
                                       self.log("[API:\(account.name)] \(msg)")
                                   }
                               },
                               finished: { ok, msg in
                                   DispatchQueue.main.async {
                                       if isMaster { self.lastEvent = "主账号: \(msg)" }
                                       else { self.followerResults[account.id] = msg }
                                       self.log("[API:\(account.name)] 结果(\(ok ? "成功" : "失败")): \(msg)")
                                       if !ok && fallback {
                                           // API 失败自动回退页面模拟（不再二次回退）
                                           self.lastEvent += " → 自动切换页面模拟模式"
                                           self.startCampaign(skuID: skuID, allowAPIFallback: false)
                                       }
                                   }
                               })
                }
            }
        }
    }

    /// 主账号自动下单指定 SKU（剪贴板/输入框确认后调用；短链先解析再进来）
    func masterAutoOrder(skuID: String) {
        startCampaign(skuID: skuID)
    }

    /// 从任意文本识别商品：直链/纯数字直接下单；3.cn / u.jd.com 短链后台解析后下单
    func autoOrderFromText(_ text: String) {
        if let sku = ClipboardWatcher.extractSKU(from: text) {
            startCampaign(skuID: sku)
            return
        }
        guard let shortLink = ShortLinkFinder.findShortLink(in: text) else {
            lastEvent = "未识别出京东商品链接或 SKU"
            return
        }
        lastEvent = "解析短链 \(shortLink)..."
        ShortLinkFinder.resolve(URL(string: shortLink)!) { [weak self] sku in
            DispatchQueue.main.async {
                guard let self else { return }
                if let sku {
                    self.startCampaign(skuID: sku)
                } else {
                    self.lastEvent = "短链解析失败（\(shortLink)），请打开京东确认商品后再试"
                }
            }
        }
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

// MARK: - 京东短链解析（3.cn / u.jd.com 推广链）：后台 WKWebView 跟随跳转提取 SKU
enum ShortLinkFinder {
    /// 从文本中提取京东短链或直链 URL
    static func findShortLink(in text: String) -> String? {
        guard text.count < 4096 else { return nil }
        let pattern = "https?://((?:3\\.cn|u\\.jd\\.com|item\\.m\\.jd\\.com|item\\.jd\\.com)/[\\w\\-./?%&=@#]+)"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        if let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
           let rg = Range(m.range(at: 1), in: text) {
            return "https://" + String(text[rg])
        }
        return nil
    }

    /// 后台加载短链，跟随跳转后从最终 URL 或页面内容提取 SKU
    static func resolve(_ url: URL, completion: @escaping (String?) -> Void) {
        let box = ResolverBox()
        box.run(url: url, completion: completion)
    }

    private final class ResolverBox: NSObject, WKNavigationDelegate {
        private var webView: WKWebView?
        private var completion: ((String?) -> Void)?
        private var timer: Timer?
        private var finished = false

        func run(url: URL, completion: @escaping (String?) -> Void) {
            self.completion = completion
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = .nonPersistent()
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 2000), configuration: cfg)
            wv.navigationDelegate = self
            webView = wv
            wv.load(URLRequest(url: url))
            // 12 秒超时兜底
            timer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
                self?.finish(nil)
            }
        }

        private func finish(_ sku: String?) {
            guard !finished else { return }
            finished = true
            timer?.invalidate()
            webView?.stopLoading()
            webView = nil
            completion?(sku)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let sku = ClipboardWatcher.extractSKU(from: webView.url?.absoluteString ?? "") {
                finish(sku)
                return
            }
            webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0,4000) : ''") { [weak self] r, _ in
                guard let self else { return }
                let text = (r as? String) ?? ""
                if let sku = ClipboardWatcher.extractSKU(from: text) {
                    self.finish(sku)
                }
                // 未提取到则等待下一次 didFinish（跳转链路）或超时兜底
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            finish(nil)
        }
    }
}
