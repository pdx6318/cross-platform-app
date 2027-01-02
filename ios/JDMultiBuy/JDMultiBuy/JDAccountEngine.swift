import WebKit
import Combine

/// 单账号引擎：独立持久化 Cookie 会话 + H5 注入自动下单流水线
final class JDAccountEngine: NSObject, ObservableObject, WKNavigationDelegate {
    let account: Account
    var config: OrderConfig

    @Published var status: String = "待机"
    @Published var currentURL: URL?

    /// 从账号下单结果回调（AppModel 收集展示）
    var onResult: ((Account, String) -> Void)?

    private var webView: WKWebView?
    private var ordered = false          // 单轮防重复提交
    private var isFollowing = false      // 从账号流水线进行中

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
        webView?.load(URLRequest(url: url))
    }

    // MARK: - 跟随下单流水线（主账号自动模式 / 从账号跟随共用）
    func triggerOrder(skuID: String? = nil) {
        let sku = skuID ?? config.skuID
        guard !sku.isEmpty,
              let url = URL(string: "https://item.m.jd.com/product/\(sku).html") else { return }
        ordered = false
        isFollowing = true
        status = "打开商品页..."
        onResult?(account, "开始")
        makeWebView().load(URLRequest(url: url))
    }

    // MARK: - 导航回调：主控检测 + 自动下单注入
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentURL = webView.url
        let urlString = webView.url?.absoluteString.lowercased() ?? ""
        let host = webView.url?.host ?? ""

        // 主账号登录态提示：从登录页回到京东主站即视为已登录
        if account.isMaster, host.contains("jd.com"),
           !urlString.contains("passport"), !urlString.contains("plogin") {
            if status == "请登录" || status == "待机" {
                status = "已登录（若页面未显示账号请重新登录）"
            }
        }

        // 主账号：命中订单成功页 → 通知全局广播
        if account.isMaster,
           config.successPatterns.contains(where: { urlString.contains($0) }) {
            status = "检测到下单成功页"
            // AppModel 回调由 View 层 onReceive 做桥接，这里直接置位标记
            NotificationCenter.default.post(name: .masterOrderSuccess, object: self)
            return
        }

        // 自动下单流水线：商品页 → 立即下单；结算页 → 提交订单
        guard isFollowing, !ordered else { return }

        if urlString.contains("item.m.jd.com") {
            status = "点击立即下单..."
            webView.evaluateJavaScript(Self.orderScript) { [weak self] _, _ in
                self?.status = "等待跳转结算页..."
            }
        } else if urlString.contains("trade.m.jd.com") || urlString.contains("trade.jd.com") {
            status = "提交订单..."
            ordered = true
            webView.evaluateJavaScript(Self.submitScript) { [weak self] result, _ in
                guard let self else { return }
                let reply = (result as? String) ?? "unknown"
                self.isFollowing = false
                if reply == "submitted" {
                    self.status = "已提交，等待结果页..."
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                        guard let self else { return }
                        let u = self.webView?.url?.absoluteString.lowercased() ?? ""
                        let ok = self.config.successPatterns.contains { u.contains($0) }
                        self.status = ok ? "✅ 下单成功" : "❓ 提交后未确认结果，请人工检查"
                        self.onResult?(self.account, self.status)
                    }
                } else {
                    self.status = "❌ 未找到提交按钮(\(reply))，请手动接管"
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

    // MARK: - 注入脚本
    // 商品页「立即下单」：多选择器 + 轮询重试（H5 结构可能变动）
    static let orderScript = """
    (function(){
      var sels = ['#InitCartUrl','.btn-buy','.buy-btn-02','a[onclick*="buy"]','.btn-buynow'];
      var attempt = 0;
      function find(){
        for (var i=0;i<sels.length;i++){
          var b = document.querySelector(sels[i]);
          if (b && b.offsetParent !== null) return b;
        }
        // 文本兜底
        var links = document.querySelectorAll('a,div,button,span');
        for (var j=0;j<links.length;j++){
          var t = links[j].textContent || '';
          if ((t.indexOf('立即下单')>-1 || t.indexOf('立即购买')>-1) && t.length < 12) return links[j];
        }
        return null;
      }
      function tick(){
        var b = find();
        if (b){ b.click(); window.webkit && window.webkit.messageHandlers; return 'clicked'; }
        if (++attempt < 20) setTimeout(tick, 300);
        return 'not-found';
      }
      return tick();
    })();
    """

    // 结算页「提交订单」
    static let submitScript = """
    (function(){
      var sels = ['#order-submit','.submit-btn','.checkout-submit','#submitOrder','a[onclick*="submitOrder"]'];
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
        if (b){ b.click(); return 'submitted'; }
        if (++attempt < 20) setTimeout(tick, 300);
        return 'not-found';
      }
      return tick();
    })();
    """
}

extension Notification.Name {
    static let masterOrderSuccess = Notification.Name("masterOrderSuccess")
}
