import Foundation

/// API 直连下单客户端（借鉴 zas023/JdBuyer JdSession.py 的 PC 接口流程）
/// 流程：同步账号 Cookie → 加购(api.m.jd.com) → 结算页取风控参数(trade.jd.com/getOrderInfo) → 提交订单(submitOrder)
/// v1.0.5：启动前检查 pt_key 登录态；每步透出 HTTP 状态与京东返回体片段，便于诊断
final class OrderAPIClient {
    let account: Account
    private let session: URLSession
    private let cookies: [HTTPCookie]
    private let UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    /// 详细进度回调（AppModel 写诊断日志用）
    var onProgress: ((String) -> Void)?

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

    /// 登录态检查：必须有 pt_key（京东 H5/PC 通用登录凭证）
    private func checkLogin() -> String? {
        let names = Set(cookies.map(\.name))
        if !names.contains("pt_key") { return "无 pt_key（未登录）" }
        if !names.contains("pt_pin") { return "无 pt_pin（登录不完整）" }
        return nil
    }

    private func diag(_ msg: String) {
        onProgress?(msg)
    }

    func cancel() { cancelled = true }

    /// 完整下单活动：orders 单循环
    func run(sku: String, quantity: Int, orders: Int, interval: TimeInterval,
             progress: @escaping (String) -> Void,
             finished: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, !self.cancelled else { return }

            // 登录态预检
            if let loginErr = self.checkLogin() {
                self.diag("Cookie 列表: \(Set(self.cookies.map(\.name)).sorted().joined(separator: ","))")
                finished(false, "❌ 登录态异常: \(loginErr)，请先在「登录」弹窗完成京东登录")
                return
            }

            var successCount = 0
            var lastMessage = ""

            for i in 1...orders {
                if self.cancelled {
                    finished(successCount > 0, "已停止（第\(successCount)单后）")
                    return
                }
                progress("API 第\(i)/\(orders)单：加入购物车...")
                let addResult = self.addCart(sku: sku, num: quantity)
                if !addResult.ok {
                    self.diag("加购响应: \(addResult.detail)")
                    finished(successCount > 0, "❌ API加购失败: \(addResult.detail)")
                    return
                }

                progress("API 第\(i)/\(orders)单：读取结算页风控参数...")
                if let err = self.prepareCheckout() {
                    self.diag("结算页异常: \(err)")
                    finished(successCount > 0, "❌ 结算页参数获取失败: \(err)")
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

    private struct StepResult { let ok: Bool; let detail: String }

    /// pcCart_jc_cartAdd：解析京东 JSON 返回的 success/message/resultCode
    private func addCart(sku: String, num: Int) -> StepResult {
        guard let url = URL(string: "https://api.m.jd.com/api") else { return StepResult(ok: false, detail: "url error") }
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
        guard let (data, resp) = try? synchronous(req) else {
            return StepResult(ok: false, detail: "网络请求失败")
        }
        let http = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let text = string(of: data)
        guard http == 200 else { return StepResult(ok: false, detail: "HTTP \(http)") }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let ok = (json["success"] as? Bool) ?? false
            let rc = json["resultCode"] as? String ?? (json["resultCode"] as? Int).map(String.init) ?? ""
            let msg = (json["message"] as? String) ?? ""
            if ok { return StepResult(ok: true, detail: "加购成功") }
            return StepResult(ok: false, detail: "rc=\(rc) msg=\(msg.isEmpty ? String(text.prefix(120)) : msg)")
        }
        return StepResult(ok: false, detail: "非JSON响应: \(String(text.prefix(150)))")
    }

    /// getOrderInfo.action：提取 eid / fp / riskControl / TrackID；失败时给出重定向目标与页面标题
    private func prepareCheckout() -> String? {
        guard let url = URL(string: "https://trade.jd.com/shopping/order/getOrderInfo.action?rid=\(Int(Date().timeIntervalSince1970 * 1000))") else { return "url error" }
        var req = URLRequest(url: url)
        req.setValue(UA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader(), forHTTPHeaderField: "Cookie")
        req.setValue("https://cart.jd.com/cart", forHTTPHeaderField: "Referer")
        guard let (data, resp) = try? synchronous(req) else { return "网络请求失败" }
        let http = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let finalURL = resp.url?.absoluteString ?? ""
        let html = string(of: data)
        diag("结算页: HTTP=\(http) len=\(html.count) url=\(finalURL.prefix(150))")

        // 登录态失效时京东会把结算页重定向到登录页
        if finalURL.contains("passport") || finalURL.contains("login") {
            return "被重定向到登录页（登录态无效）"
        }
        eid = extractInput(named: "eid", from: html)
        fp = extractInput(named: "fp", from: html)
        riskControl = extractInput(named: "riskControl", from: html)
        trackID = extractInput(named: "TrackID", from: html)
        let hasAddr = html.contains("sendAddr") || html.contains("consignee") || html.contains("收货人")
        if hasAddr || (!eid.isEmpty && !trackID.isEmpty) {
            diag("风控参数: eid=\(eid.isEmpty ? "空" : "有") fp=\(fp.isEmpty ? "空" : "有") risk=\(riskControl.isEmpty ? "空" : "有") track=\(trackID.isEmpty ? "空" : "有")")
            return nil
        }
        // 给出页面标题帮助定位（购物车为空/无结算会话时的页面不同）
        let title = extractTitle(from: html)
        return "未找到结算要素(addr=\(hasAddr) eid空=\(eid.isEmpty) track空=\(trackID.isEmpty)) title=\(title) body前80=\(html.plainBodyPrefix)"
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

        guard let (data, resp) = try? synchronous(req) else { return (false, "", "网络请求失败") }
        let text = string(of: data)
        let http = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let finalURL = resp.url?.absoluteString ?? ""
        diag("提交: HTTP=\(http) url=\(finalURL.prefix(120)) resp=\(String(text.prefix(150)))")
        if finalURL.contains("passport") || finalURL.contains("login") {
            return (false, "", "被重定向到登录页（登录态无效）")
        }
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

    private func extractTitle(from html: String) -> String {
        if let re = try? NSRegularExpression(pattern: "<title>([^<]*)</title>"),
           let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           m.numberOfRanges > 1,
           let rg = Range(m.range(at: 1), in: html) {
            return String(html[rg])
        }
        return "-"
    }
}

private extension String {
    /// 取 <body> 附近可读文本前 80 字符（粗略去标签），用于诊断无结算要素的页面内容
    var plainBodyPrefix: String {
        let noTags = replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return String(noTags.prefix(80))
    }
}
