import Foundation

// 播放地址解析：episodes[].url 两种形态
// 1) 直接 http(s)://....m3u8 → 直接播
// 2) "player_id@id"（如 178314@1）→ 查 parser 表替换 %s 请求解析接口 → 从响应中提取 m3u8
enum PlayResolver {

    // parser 表（节选自原包 default_config.json parser[]，player_id → 解析接口）
    static let parsers: [String: String] = [
        "hema":   "http://ccs.js.tt.didian.site/jx/xc.php?url=%s",
        "xm3u8":  "http://ccs.js.tt.didian.site/jx/xc.php?url=%s",
        "xiaocao":"http://ccs.js.hh.gzbaoxian.com/jx/xc1.php?url=%s",
        "jm3u8":  "http://82.156.24.206:12345/jx/jx.php?url=%s",
        "hm3u8":  "http://82.156.24.206:12345/jx/jx.php?url=%s",
        "meiju":  "http://82.156.24.206:12345/jx/jx.php?url=%s",
        "xj":     "http://82.156.24.206:12345/jx/xj22.php?url=%s",
        "xm":     "http://152.136.196.209:12345/jx/xm.php?url=%s",
        "huagu":  "http://152.136.196.209:12345/jx/jxh.php?url=%s",
        "xhs":    "http://152.136.181.200:5500/jx/xhs.php?id=%s",
        "bl":     "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=bl&id=%s",
        "xrk":    "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=xrk&id=%s",
        "sg":     "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=sg&id=%s",
        "cm":     "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=cm&id=%s",
        "madou":  "http://101.42.92.211:5200/jx/jx.php?id=%s",
        "pp":     "http://ccs.js.yy.gzbaoxian.com/jx/ss.php?id=%s",
        "ffzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "bfzy":   "http://49.232.251.44:894/jx/bf.php?url=%s",
        "sdzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "snzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "thzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "wjzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "kkzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "tkzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "lzzy":   "http://ccs.js.hh.gzbaoxian.com/jx/ff.php?url=%s",
        "jszy":   "http://ccs.js.hh.gzbaoxian.com/jx/jss.php?url=%s",
        "jyzy":   "http://ccs.js.hh.gzbaoxian.com/jx/js.php?url=%s",
        "djzy":   "http://ccs.js.hh.gzbaoxian.com/jx/dj.php?url=%s",
        "qyzy":   "http://ccs.js.hh.gzbaoxian.com/jx/qy.php?url=%s",
        "douban": "http://ccs.js.hh.gzbaoxian.com/jx/db.php?url=%s",
        "jzzy":   "http://101.42.92.211:5560/jx/ht.php?url=%s",
        "hmjc":   "http://101.42.92.211:5560/jx/dj.php?url=%s",
        "yunbo":  "http://ccs.js.hh.gzbaoxian.com/jx/app.php?url=%s",
    ]

    static func isDirect(_ url: String) -> Bool {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("http://") || t.hasPrefix("https://")
    }

    /// 请求解析接口并提取直链
    private static func fetchParse(_ tpl: String, param: String) async throws -> URL {
        // 参数做 query 编码（安卓 Uri.encode 近似：保留不转义常用字符）
        let encoded = param.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "-_.~").union(.alphanumerics)) ?? param
        let raw = tpl.replacingOccurrences(of: "%s", with: encoded)

        // http 失败自动尝试 https
        var lastError: Error = APIError(message: "线路解析失败")
        for candidate in [raw, raw.hasPrefix("http://") ? ("https://" + raw.dropFirst(7)) : raw] {
            guard let u = URL(string: candidate) else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = 15
            req.setValue("Mozilla/5.0 (Linux; Android 12; Redmi K30) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36", forHTTPHeaderField: "User-Agent")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    lastError = APIError(message: "线路响应错误(\(http.statusCode))")
                    continue
                }
                let text = String(decoding: data, as: UTF8.self)
                if let found = extractStreamURL(from: text) {
                    return found
                }
                lastError = APIError(message: "线路返回数据无直链")
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 从响应文本提取可播直链：先 JSON 深度找 url 字段，再正则兜底
    static func extractStreamURL(from text: String) -> URL? {
        // 1) JSON 深度查找（url / play_url / playUrl / data.url ...）
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let u = deepFindStreamURL(obj) { return URL(string: u) }
        }
        // 2) 正则兜底（HTML / JSON 转义 \/ 均可）
        let pattern = #"https?(?::|%3A|%3a)(?:/|%2F|%2f){1,2}[^\s"'<>\\]*\.(?:m3u8|mp4|flv)[^\s"'<>\\]*"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        var found = ns.substring(with: m.range)
        found = found.replacingOccurrences(of: "\\/", with: "/")
        found = found.replacingOccurrences(of: "%2F", with: "/").replacingOccurrences(of: "%2f", with: "/")
        found = found.replacingOccurrences(of: "%3A", with: ":").replacingOccurrences(of: "%3a", with: ":")
        return URL(string: found)
    }

    /// 递归在 JSON 对象/数组里找第一个 m3u8/mp4 直链字符串
    private static func deepFindStreamURL(_ node: Any, depth: Int = 0) -> String? {
        if depth > 8 { return nil }
        if let s = node as? String {
            let l = s.lowercased()
            if (l.contains(".m3u8") || l.contains(".mp4") || l.contains(".flv")),
               l.hasPrefix("http://") || l.hasPrefix("https://") {
                return s
            }
            return nil
        }
        if let dict = node as? [String: Any] {
            // 常见字段优先
            for key in ["url", "play_url", "playUrl", "vurl", "link", "source", "data", "list", "info"] {
                if let v = dict[key] {
                    if let s = deepFindStreamURL(v, depth: depth + 1) { return s }
                }
            }
            for (_, v) in dict {
                if let s = deepFindStreamURL(v, depth: depth + 1) { return s }
            }
        }
        if let arr = node as? [Any] {
            for v in arr {
                if let s = deepFindStreamURL(v, depth: depth + 1) { return s }
            }
        }
        return nil
    }

    /// 解析成可直接播放的 URL；失败抛错
    static func resolve(_ raw: String) async throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDirect(trimmed) {
            guard let u = URL(string: trimmed) else { throw APIError(message: "播放地址无效") }
            return u
        }
        // 兼容 URL 编码过的整体（如 hema%40xxx）
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if isDirect(decoded) {
            guard let u = URL(string: decoded) else { throw APIError(message: "播放地址无效") }
            return u
        }
        // 形态: player_id@id
        guard let at = decoded.firstIndex(of: "@") else {
            throw APIError(message: "未知播放地址格式")
        }
        let playerId = String(decoded[..<at])
        let id = String(decoded[decoded.index(after: at)...])
        guard let tpl = parsers[playerId] else {
            throw APIError(message: "暂不支持该线路(\(playerId))")
        }
        return try await fetchParse(tpl, param: id)
    }
}
