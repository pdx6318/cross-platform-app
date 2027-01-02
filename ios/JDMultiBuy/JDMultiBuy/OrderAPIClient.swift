import Foundation

/// API 直连下单客户端（借鉴 zas023/JdBuyer JdSession.py 的 PC 接口流程）
/// 流程：同步账号 Cookie → 加购(api.m.jd.com) → 结算页取风控参数(trade.jd.com/getOrderInfo) → 提交订单(submitOrder)
/// 接口有效性待核实：京东近年加强风控，失败时上层自动回退页面模拟模式
final class OrderAPIClient {
    let account: Account
    private let session: URLSession
    private let cookies: [HTTPCookie]
    private let UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private(set) var cancelled = false
    private var riskControl = ""
    private var trackID = ""
    private var eid = ""
    private var fp = ""

    init(account: Account, cookies: [HTTPCookie]) {
        self.account = account
        self.cookies = cookies
        let cfg = URLSessionConfiguration.default
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 15
        session = URLSession(configuration: cfg)
    }

    /// 手动拼 Cookie 头（每账号独立会话，避免 HTTPCookieStorage.shared 串号）
    private func cookieHeader() -> String {
        cookies.filter { $0.domain.contains("jd.com") }
               .map { "\($0.name)=\($0.value)" }
               .joined(separator: "; ")
    }

    func cancel() { cancelled = true }

    /// 完整下单活动：orders 单循环
    func run(sku: String, quantity: Int, orders: Int, interval: TimeInterval,
             progress: @escaping (String) -> Void,
             finished: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, !self.cancelled else { return }
            var successCount = 0
            var lastMessage = ""

            for i in 1...orders {
                if self.cancelled {
                    finished(successCount > 0, "已停止（第\(successCount)单后）")
                    return
                }
                progress("API 第\(i)/\(orders)单：加入购物车...")
                let addOK = self.addCart(sku: sku, num: quantity)
                if !addOK {
                    finished(successCount > 0, "❌ API加购失败（可能无货/需预约/接口失效），建议切回页面模拟模式")
                    return
                }

                progress("API 第\(i)/\(orders)单：读取结算页风控参数...")
                if !self.prepareCheckout() {
                    finished(successCount > 0, "❌ 结算页参数获取失败（接口可能已变更），建议切回页面模拟模式")
                    return
                }

                progress("API 第\(i)/\(orders)单：提交订单...")
                let (ok, orderId, msg) = self.submit()
                if ok {
                    successCount += 1
                    lastMessage = "✅ 第\(i)单提交成功，订单号 \(orderId)"
                    progress(lastMessage)
                } else {
                    lastMessage = "❌ 提交失败: \(msg)"
                    progress(lastMessage)
                    if msg.contains("无货") || msg.contains("库存") || msg.contains("预约") {
                        finished(successCount > 0, "🚫 " + msg)
                        return
                    }
                }

                if i < orders && !self.cancelled {
                    Thread.sleep(forTimeInterval: interval)
                }
            }
            finished(successCount > 0, successCount > 0
                     ? "API 模式完成：\(successCount)/\(orders) 单提交成功"
                     : "❌ API 模式全部失败: \(lastMessage)")
        }
    }

    // MARK: - 接口实现（对应 JdSession.py）

    /// pcCart_jc_cartAdd
    private func addCart(sku: String, num: Int) -> Bool {
        guard let url = URL(string: "https://api.m.jd.com/api") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(UA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        req.setValue("https://cart.jd.com", forHTTPHeaderField: "Origin")
        req.setValue("https://cart.jd.com", forHTTPHeaderField: "Referer")
        let body = "{\"operations\":[{\"carttype\":1,\"TheSkus\":[{\"Id\":\"\(sku)\",\"num\":\(num)}]}]}"
        let params = "functionId=pcCart_jc_cartAdd&appid=JDC_mall_cart&loginType=3&body=\(addingPercentEncoding(body))"
        req.httpBody = params.data(using: .utf8)
        guard let (data, resp) = try? synchronous(req), isHTTPSuccess(resp) else { return false }
        return string(of: data).contains("\"success\":true") || string(of: data).contains("\"success\": 1")
    }

    /// getOrderInfo.action：提取 eid / fp / riskControl / TrackID
    private func prepareCheckout() -> Bool {
        guard let url = URL(string: "https://trade.jd.com/shopping/order/getOrderInfo.action?rid=\(Int(Date().timeIntervalSince1970 * 1000))") else { return false }
        var req = URLRequest(url: url)
        req.setValue(UA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        req.setValue("https://cart.jd.com/cart", forHTTPHeaderField: "Referer")
        guard let (data, resp) = try? synchronous(req), isHTTPSuccess(resp) else { return false }
        let html = string(of: data)
        eid = extractInput(named: "eid", from: html)
        fp = extractInput(named: "fp", from: html)
        riskControl = extractInput(named: "riskControl", from: html)
        trackID = extractInput(named: "TrackID", from: html)
        // 页面无收货地址区块时说明登录态/流程异常
        return html.contains("sendAddr") || (!eid.isEmpty && !trackID.isEmpty)
    }

    /// submitOrder.action
    private func submit() -> (Bool, String, String) {
        guard let url = URL(string: "https://trade.jd.com/shopping/order/submitOrder.action") else {
            return (false, "", "url error")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(UA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        req.setValue("trade.jd.com", forHTTPHeaderField: "Host")
        req.setValue("https://trade.jd.com/shopping/order/getOrderInfo.action", forHTTPHeaderField: "Referer")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        let form = [
            "overseaPurchaseCookies": "",
            "vendorRemarks": "[]",
            "submitOrderParam.sopNotPutInvoice": "false",
            "submitOrderParam.trackID": trackID,
            "submitOrderParam.ignorePriceChange": "0",
            "submitOrderParam.btSupport": "0",
            "riskControl": riskControl,
            "submitOrderParam.isBestCoupon": "1",
            "submitOrderParam.jxj": "1",
            "submitOrderParam.trackId": trackID,
            "submitOrderParam.eid": eid,
            "submitOrderParam.fp": fp,
            "submitOrderParam.needCheck": "1",
        ]
        let encoded = form.map { "\($0.key)=\(addingPercentEncoding($0.value))" }.joined(separator: "&")
        req.httpBody = encoded.data(using: .utf8)

        guard let (data, _) = try? synchronous(req) else { return (false, "", "网络请求失败") }
        let text = string(of: data)
        // {"success":true,"orderId":123}
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let ok = (json["success"] as? Bool) ?? false
            let orderId = json["orderId"] ?? json["orderIdList"]
            let msg = (json["message"] as? String) ?? (json["resultMsg"] as? String) ?? text.prefix(120).description
            return (ok, orderId.map { "\($0)" } ?? "", msg)
        }
        return (false, "", text.isEmpty ? "空响应" : String(text.prefix(150)))
    }

    // MARK: - 工具

    private func synchronous(_ req: URLRequest) -> (Data, URLResponse)? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: (Data, URLResponse)?
        session.dataTask(with: req) { data, resp, _ in
            if let data, let resp { result = (data, resp) }
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 20)
        return result
    }

    private func isHTTPSuccess(_ resp: URLResponse) -> Bool {
        (resp as? HTTPURLResponse)?.statusCode == 200
    }

    private func string(of data: Data) -> String {
        String(data: data, encoding: .utf8) ?? ""
    }

    private func addingPercentEncoding(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    /// 从结算页 HTML 提取 <input id="xxx" value="yyy">（兼容属性顺序变化）
    private func extractInput(named name: String, from html: String) -> String {
        for pattern in ["<input[^>]*id=\"\(name)\"[^>]*value=\"([^\"]*)\"",
                        "<input[^>]*value=\"([^\"]*)\"[^>]*id=\"\(name)\""] {
            if let re = try? NSRegularExpression(pattern: pattern),
               let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               m.numberOfRanges > 1,
               let rg = Range(m.range(at: 1), in: html) {
                return String(html[rg])
            }
        }
        return ""
    }
}
