import WebKit
import Combine

/// 单账号引擎：独立持久化 Cookie 会话 + H5 注入自动下单流水线
/// 支持多单循环、中途停止、库存/开抢检测、结算页数量注入、付款模式
final class JDAccountEngine: NSObject, ObservableObject, WKNavigationDelegate {
    let account: Account
    var config: OrderConfig

    @Published var status: String = "待机"
    @Published var currentURL: URL?
    @Published var username: String = ""          // 主账号昵称（登录后获取）
    @Published var completedOrders: Int = 0       // 已成功提交单数

    /// 下单结果回调（AppModel 收集展示）
    var onResult: ((Account, String) -> Void)?

    private var webView: WKWebView?
    private var ordered = false          // 单轮防重复提交
    private var isFollowing = false      // 流水线进行中
    private var stopRequested = false    // 用户停止标志
    private var activeSKU: String = ""
    private var pendingQty = 1           // 本轮结算页待注入数量
    private var pcFallbackTried = false  // m 站失败后是否已切 PC 站重试
    private var userInfoFetcher: UserInfoFetcher?

    init(account: Account, config: OrderConfig) {
        self.account = account
        self.config = config
        super.init()
    }

    // MARK: - WebView 创建（iOS 17+ 按标识符持久化，每账号独立 Cookie；旧系统回退共享会话）
    func makeWebView() -> WKWebView {
        if let wv = webView { return wv }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = AccountDataStores.store(for: account)
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        webView = wv
        return wv
    }

    /// 打开登录页（人工扫码/密码登录，Cookie 存独立 DataStore）
    func openLogin() {
        guard let url = URL(string: config.loginURL) else { return }
        status = "请登录"
        makeWebView().load(URLRequest(url: url))
    }

    /// 用户请求停止：终止当前流水线与多单循环
    func stop() {
        stopRequested = true
        isFollowing = false
        ordered = true
        if status.contains("下单") || status.contains("提交") {
            status = "⏹ 已停止"
        }
        onResult?(account, "已停止")
    }

    // MARK: - 下单流水线（主/从账号共用，支持多单循环）
    func triggerOrder(skuID: String? = nil) {
        let sku = skuID ?? config.skuID
        guard !sku.isEmpty,
              let url = URL(string: "https://item.m.jd.com/product/\(sku).html") else { return }
        stopRequested = false
        ordered = false
        isFollowing = true
        pcFallbackTried = false
        activeSKU = sku
        pendingQty = config.quantity
        completedOrders = 0
        status = "打开商品页..."
        onResult?(account, "开始")
        makeWebView().load(URLRequest(url: url))
    }

    /// 提交成功后的后续（下一单或收尾）
    private func afterOrderSuccess() {
        completedOrders += 1
        if stopRequested {
            status = "⏹ 已停止（第\(completedOrders)单后）"
            onResult?(account, status)
            isFollowing = false
            return
        }
        if completedOrders < config.targetOrders {
            status = "第\(completedOrders)单完成，\(config.orderInterval)s 后提交下一单..."
            onResult?(account, status)
            DispatchQueue.main.asyncAfter(deadline: .now() + config.orderInterval) { [weak self] in
                guard let self, !self.stopRequested else { return }
                self.ordered = false
                self.isFollowing = true
                self.pendingQty = self.config.quantity
                self.status = "打开商品页(第\(self.completedOrders + 1)单)..."
                if let url = URL(string: "https://item.m.jd.com/product/\(self.activeSKU).html") {
                    self.makeWebView().load(URLRequest(url: url))
                }
            }
        } else {
            isFollowing = false
            status = "✅ 全部 \(completedOrders) 单提交完成"
            onResult?(account, status)
            // 收尾：恢复默认 UA（PC 兜底时改过）
            webView?.customUserAgent = nil
            // 仅提交模式：离开收银台
            if !config.autoOpenCashier {
                webView?.load(URLRequest(url: URL(string: "https://www.jd.com")!))
            }
        }
    }

    // MARK: - 导航回调
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentURL = webView.url
        let urlString = webView.url?.absoluteString.lowercased() ?? ""
        let host = webView.url?.host ?? ""

        // 主账号登录态提示 + 获取用户名
        if account.isMaster, host.contains("jd.com"),
           !urlString.contains("passport"), !urlString.contains("plogin"),
           username.isEmpty {
            if status == "请登录" || status == "待机" {
                status = "已登录"
            }
            fetchUserName()
        }

        // 主账号：命中订单成功页 → 通知全局广播
        if account.isMaster,
           config.successPatterns.contains(where: { urlString.contains($0) }) {
            status = "检测到下单成功页"
            NotificationCenter.default.post(name: .masterOrderSuccess, object: self)
            // 多单循环继续
            if isFollowing { afterOrderSuccess() }
            return
        }

        // 从账号成功页判定
        if !account.isMaster, isFollowing,
           config.successPatterns.contains(where: { urlString.contains($0) }) {
            afterOrderSuccess()
            return
        }

        guard isFollowing, !ordered else { return }

        // 京东风控验证页（cfe.m.jd.com/risk_handler，标题"京东验证"）：
        // 不终止流水线，暂停等待人工过滑块；验证通过跳回商品页后 didFinish 自动继续
        if urlString.contains("risk_handler") || urlString.contains("cfe.m.jd.com") {
            status = "⚠️ 触发风控验证，请点「验证」人工完成滑块"
            onResult?(account, "触发京东风控验证页 → 点主控页「验证」按钮过滑块，过验后自动继续")
            return
        }

        // 登录页跳转检测：流水线中被带到登录页说明该账号登录态失效（此前会无声卡死）
        if urlString.contains("passport") || urlString.contains("plogin") || urlString.contains("/login") {
            isFollowing = false
            status = "❌ 该账号未登录或登录态失效，请先登录"
            onResult?(account, "被跳转到登录页: \(urlString.prefix(100)) → 请先登录该账号")
            return
        }

        // 商品页：库存/开抢检测 → 点击立即下单
        if urlString.contains("item.m.jd.com") || urlString.contains("item.jd.com") {
            status = "检查库存并点击立即下单..."
            let onMobile = urlString.contains("item.m.jd.com")
            webView.evaluateJavaScript(Self.orderAndStockScript) { [weak self] result, _ in
                guard let self else { return }
                let reply = (result as? String) ?? "not-found"
                if reply.hasPrefix("oos:") {
                    self.isFollowing = false
                    self.status = "🚫 " + reply.dropFirst(4) + "（已停止本商品下单）"
                    self.onResult?(self.account, self.status)
                } else if reply == "clicked" {
                    self.status = "已点击立即下单，等待结算页..."
                } else if onMobile && !self.pcFallbackTried {
                    // m 站找不到按钮 → 切 PC 站页面重试（PC 页面结构稳定：#InitCartUrl → trade.jd.com）
                    self.pcFallbackTried = true
                    self.status = "m站未找到下单按钮，切换 PC 站重试..."
                    self.onResult?(self.account, "m站按钮未命中，切 PC 站 item.jd.com 重试")
                    let wv = self.makeWebView()
                    wv.customUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
                    if let pcURL = URL(string: "https://item.jd.com/\(self.activeSKU).html") {
                        wv.load(URLRequest(url: pcURL))
                    }
                } else {
                    // 彻底失败：dump 页面诊断信息（URL/标题/可见按钮文本）
                    webView.evaluateJavaScript(Self.dumpButtonsScript) { info, _ in
                        let diag = (info as? String) ?? ""
                        self.isFollowing = false
                        self.status = "❌ 未找到下单按钮（诊断已写入日志）"
                        self.onResult?(self.account,
                                       "按钮未命中 | URL: \(urlString.prefix(110)) | 页面: \(diag.prefix(320))")
                    }
                }
            }
        }
        // 结算页：注入数量 → 提交订单
        else if urlString.contains("trade.m.jd.com") || urlString.contains("trade.jd.com") {
            status = "结算页：设置数量 \(pendingQty)..."
            let qtyScript = Self.quantityScript(replacing: "QTY_PLACEHOLDER", with: String(pendingQty))
            webView.evaluateJavaScript(qtyScript) { [weak self] _, _ in
                guard let self, !self.stopRequested else { return }
                // 数量注入后稍等再提交
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self else { return }
                    guard !self.stopRequested else {
                        self.status = "⏹ 已停止"
                        return
                    }
                    self.status = "提交订单..."
                    self.ordered = true
                    self.submitOrder(webView)
                }
            }
        }
    }

    /// 提交订单并判定结果（离开结算页即视为提交成功）
    private func submitOrder(_ webView: WKWebView) {
        webView.evaluateJavaScript(Self.submitScript) { [weak self] result, _ in
            guard let self else { return }
            let reply = (result as? String) ?? "unknown"
            if reply != "submitted" {
                // 重试点击
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self, self.isFollowing, !self.stopRequested else { return }
                    webView.evaluateJavaScript(Self.submitScript) { [weak self] r2, _ in
                        guard let self else { return }
                        let reply2 = (r2 as? String) ?? "unknown"
                        if reply2 != "submitted" {
                            self.isFollowing = false
                            self.status = "❌ 未找到提交按钮（诊断已写入日志）"
                            self.onResult?(self.account,
                                           "提交按钮未命中 | URL: \(webView.url?.absoluteString.prefix(110) ?? "") | 候选: \(reply2.prefix(200))")
                        }
                    }
                }
            }
            // 成功与否由后续导航判定
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, self.isFollowing, self.ordered else { return }
                let u = self.webView?.url?.absoluteString.lowercased() ?? ""
                let leftCheckout = !u.contains("trade.m.jd.com") && !u.contains("trade.jd.com")
                let ok = leftCheckout || self.config.successPatterns.contains { u.contains($0) }
                if ok {
                    self.status = "第\(self.completedOrders + 1)单已提交"
                    self.afterOrderSuccess()
                } else {
                    self.isFollowing = false
                    self.status = "❓ 提交后仍在结算页（可能余额/风控拦截），请人工检查"
                    self.onResult?(self.account, self.status)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if isFollowing {
            status = "❌ 页面加载失败: \(error.localizedDescription)"
            onResult?(account, status)
        }
    }

    // MARK: - 主账号用户名获取（独立临时 WebView，同一 Cookie 会话）
    private func fetchUserName() {
        let fetcher = UserInfoFetcher(dataStore: AccountDataStores.store(for: account)) { [weak self] name in
            DispatchQueue.main.async {
                if let name, !name.isEmpty {
                    self?.username = name
                    self?.status = "已登录：\(name)"
                }
            }
        }
        userInfoFetcher = fetcher
        fetcher.start()
    }

    // MARK: - 注入脚本
    // 商品页：先检测库存/开抢关键词，再点击「立即下单」（Promise 异步轮询，evaluateJavaScript 等待 resolve）
    static let orderAndStockScript = """
    (function(){
      return new Promise(function(resolve){
        var badWords = ['无货','缺货','到货通知','已下柜','售罄','尚未开始','未开始','请预约','库存不足'];
        var bodyText = document.body ? document.body.innerText : '';
        if (bodyText.length < 8000) {
          for (var i=0;i<badWords.length;i++){
            if (bodyText.indexOf(badWords[i]) > -1) { resolve('oos:' + badWords[i]); return; }
          }
        }
        var sels = ['#InitCartUrl','.btn-buy','.buy-btn-02','.btn-buynow','a[onclick*="buy"]','[class*="buynow"]','[class*="buyBtn"]'];
        var attempt = 0;
        function find(){
          for (var i=0;i<sels.length;i++){
            var b = document.querySelector(sels[i]);
            if (b && b.offsetParent !== null) return b;
          }
          var links = document.querySelectorAll('a,div,button,span');
          for (var j=0;j<links.length;j++){
            var t = links[j].textContent || '';
            if ((t.indexOf('立即下单')>-1 || t.indexOf('立即购买')>-1) && t.length < 12) return links[j];
          }
          return null;
        }
        function tick(){
          var b = find();
          if (b){ b.click(); resolve('clicked'); return; }
          if (++attempt < 20) { setTimeout(tick, 300); return; }
          resolve('not-found');
        }
        tick();
      });
    })();
    """

    // 结算页数量注入（QTY 占位替换）
    static func quantityScript(replacing placeholder: String, with value: String) -> String {
        quantityScriptTemplate.replacingOccurrences(of: placeholder, with: value)
    }
    static let quantityScriptTemplate = """
    (function(){
      var n = QTY_PLACEHOLDER;
      if (!n || n < 1) return 'qty-skip';
      var inp = document.querySelector('input.quantity-input, .quantity input, #quantity, input[type="number"], .nums input');
      if (inp){
        var proto = Object.getPrototypeOf(inp);
        var desc = Object.getOwnPropertyDescriptor(proto, 'value');
        if (desc && desc.set){ desc.set.call(inp, String(n)); }
        else { inp.value = String(n); }
        inp.dispatchEvent(new Event('input', {bubbles:true}));
        inp.dispatchEvent(new Event('change', {bubbles:true}));
        return 'qty-set';
      }
      var plus = document.querySelector('.quantity-plus, .plus, .nums .plus, a[onclick*="addNum"]');
      if (plus){ for (var i=1;i<n;i++){ plus.click(); } return 'qty-clicked'; }
      return 'qty-not-found';
    })();
    """

    // 结算页「提交订单」（Promise 异步轮询，等待真实点击结果）
    static let submitScript = """
    (function(){
      return new Promise(function(resolve){
        var sels = ['#order-submit','.submit-btn','.checkout-submit','#submitOrder','a[onclick*="submitOrder"]','[class*="submit"]'];
        var attempt = 0;
        function find(){
          for (var i=0;i<sels.length;i++){
            var b = document.querySelector(sels[i]);
            if (b && b.offsetParent !== null) return b;
          }
          var els = document.querySelectorAll('a,div,button,span');
          for (var j=0;j<els.length;j++){
            var t = els[j].textContent || '';
            if (t.indexOf('提交订单')>-1 && t.length < 12) return els[j];
          }
          return null;
        }
        function tick(){
          var b = find();
          if (b){ b.click(); resolve('submitted'); return; }
          if (++attempt < 15) { setTimeout(tick, 300); return; }
          var out = [];
          var els = document.querySelectorAll('a,button');
          for (var k=0;k<els.length && out.length<8;k++){
            var t = (els[k].textContent||'').trim();
            if (t.length>0 && t.length<15) out.push(t);
          }
          resolve('not-found|' + out.join(','));
        }
        tick();
      });
    })();
    """

    // 诊断脚本：页面标题 + 可见可点元素文本（写入日志帮助定位页面改版/无货/未登录页）
    static let dumpButtonsScript = """
    (function(){
      var out = [];
      var els = document.querySelectorAll('a,button,[role="button"]');
      for (var i=0;i<els.length && out.length<15;i++){
        var e = els[i];
        var t = (e.textContent||'').trim().replace(/\\s+/g,' ');
        if (t.length>0 && t.length<20 && e.offsetParent!==null) out.push(t);
      }
      return (document.title||'-') + ' | ' + out.join(',');
    })();
    """
}

// MARK: - 用户信息获取器（临时 WebView 带同源 Cookie 请求京东用户接口）
/// 接口 wq.jd.com/user/info/QueryUserInfo 为历史公开 JSONP 接口，若京东下线则回退显示「已登录」
final class UserInfoFetcher: NSObject, WKNavigationDelegate {
    private let dataStore: WKWebsiteDataStore
    private let completion: (String?) -> Void
    private var webView: WKWebView?
    private var timeout: Timer?

    init(dataStore: WKWebsiteDataStore, completion: @escaping (String?) -> Void) {
        self.dataStore = dataStore
        self.completion = completion
        super.init()
    }

    func start() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        webView = wv
        if let url = URL(string: "https://wq.jd.com/user/info/QueryUserInfo?callback=_") {
            wv.load(URLRequest(url: url))
        }
        timeout = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            self?.finish(nil)
        }
    }

    private func finish(_ name: String?) {
        timeout?.invalidate()
        timeout = nil
        webView = nil
        completion(name)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0,2000) : ''") { [weak self] r, _ in
            guard let self else { return }
            let text = (r as? String) ?? ""
            if let re = try? NSRegularExpression(pattern: "\"(?:nickname|nick|pin)\"\\s*:\\s*\"([^\"]+)\""),
               let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges > 1,
               let rg = Range(m.range(at: 1), in: text) {
                self.finish(String(text[rg]))
            } else {
                self.finish(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(nil)
    }
}

extension Notification.Name {
    static let masterOrderSuccess = Notification.Name("masterOrderSuccess")
}
