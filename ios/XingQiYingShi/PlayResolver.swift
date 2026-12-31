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
        url.lowercased().hasPrefix("http")
    }

    /// 解析成可直接播放的 URL；失败抛错
    static func resolve(_ raw: String) async throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDirect(trimmed) {
            guard let u = URL(string: trimmed) else { throw APIError(message: "播放地址无效") }
            return u
        }
        // 形态: player_id@id
        guard let at = trimmed.firstIndex(of: "@") else {
            throw APIError(message: "未知播放地址格式")
        }
        let playerId = String(trimmed[..<at])
        let id = String(trimmed[trimmed.index(after: at)...])
        guard let tpl = parsers[playerId] else {
            throw APIError(message: "暂不支持该线路(\(playerId))")
        }
        let reqURL = URL(string: tpl.replacingOccurrences(of: "%s", with: id))!
        var req = URLRequest(url: reqURL)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let text = String(decoding: data, as: UTF8.self)
        // 从 JSON/HTML 响应里抓 m3u8 / mp4 直链
        let pattern = #"https?://[^\s"'<>\\]+\.(?:m3u8|mp4)[^\s"'<>\\]*"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else {
            throw APIError(message: "线路解析失败")
        }
        let found = text[r].replacingOccurrences(of: "\\/", with: "/")
        guard let u = URL(string: found) else { throw APIError(message: "播放地址无效") }
        return u
    }
}
