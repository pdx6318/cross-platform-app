import Foundation

// MARK: - 配置模型（/config 全量下发 + 静态兜底）

struct HeaderKV: Decodable {
    let key: String?
    let value: String?
}

struct ParserEntry: Decodable {
    let playerId: String?
    let url: String?
    let url2: String?
    let enable: Int?
    let headers: [HeaderKV]?
    let headers2: [HeaderKV]?
    let playerName: String?
    let playerDesc: String?
    let noParseRule: String?   // 命中即直链播放（对齐安卓 fitNoParse）

    enum CodingKeys: String, CodingKey {
        case playerId = "player_id"
        case url, url2, enable, headers, headers2
        case playerName = "player_name"
        case playerDesc = "player_desc"
        case noParseRule = "no_parse_rule"
    }

    init(playerId: String?, url: String?, url2: String? = nil, enable: Int?, headers: [HeaderKV]? = nil, playerName: String? = nil, noParseRule: String? = nil) {
        self.playerId = playerId
        self.url = url
        self.url2 = url2
        self.enable = enable
        self.headers = headers
        self.headers2 = nil
        self.playerName = playerName
        self.playerDesc = nil
        self.noParseRule = noParseRule
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playerId = try? c.decode(String.self, forKey: .playerId)
        url = try? c.decode(String.self, forKey: .url)
        url2 = try? c.decode(String.self, forKey: .url2)
        enable = Self.flexInt(c, .enable)
        headers = try? c.decode([HeaderKV].self, forKey: .headers)
        headers2 = try? c.decode([HeaderKV].self, forKey: .headers2)
        playerName = try? c.decode(String.self, forKey: .playerName)
        playerDesc = try? c.decode(String.self, forKey: .playerDesc)
        noParseRule = try? c.decode(String.self, forKey: .noParseRule)
    }

    static func flexInt(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Int? {
        if let i = try? c.decode(Int.self, forKey: k) { return i }
        if let s = try? c.decode(String.self, forKey: k) { return Int(s) }
        return nil
    }
}

struct SrcEntry: Decodable {
    let yUrl: String?
    let eUrl: String?
    let sUrl: String?
    let enable: Int?
    let qSubstr: String?
    let hSubstr: String?

    enum CodingKeys: String, CodingKey {
        case yUrl, eUrl, sUrl, enable, qSubstr, hSubstr
    }

    init(yUrl: String?, eUrl: String? = nil, sUrl: String? = nil, enable: Int) {
        self.yUrl = yUrl
        self.eUrl = eUrl
        self.sUrl = sUrl
        self.enable = enable
        self.qSubstr = nil
        self.hSubstr = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        yUrl = try? c.decode(String.self, forKey: .yUrl)
        eUrl = try? c.decode(String.self, forKey: .eUrl)
        sUrl = try? c.decode(String.self, forKey: .sUrl)
        enable = Self.flexInt(c, .enable)
        qSubstr = try? c.decode(String.self, forKey: .qSubstr)
        hSubstr = try? c.decode(String.self, forKey: .hSubstr)
    }

    static func flexInt(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Int? {
        if let i = try? c.decode(Int.self, forKey: k) { return i }
        if let s = try? c.decode(String.self, forKey: k) { return Int(s) }
        return nil
    }
}

// 解析接口响应（AES 解密后）：{"code":"200","type":"keymp4","key":"...","url":"...","headers":""}
// type=keymp4 时 url 为 CENC 加密 mp4，key 为 16 字节 hex 解密密钥（KeyMp4Decryptor 处理）
struct ParseResp: Decodable {
    let code: String?
    let type: String?
    let key: String?
    let url: String?
    let headers: String?
}

// MARK: - 运行时配置（/config 全量，一次会话加载一次）

final class PlayConfig {
    static let shared = PlayConfig()
    private let lock = NSLock()
    private(set) var parsers: [String: ParserEntry] = [:]
    private(set) var srcs: [String: SrcEntry] = [:]
    private(set) var loaded = false
    private var loadingTask: Task<Void, Never>?

    // 三步源：player_id → 配置里的 src 键（对齐安卓 1.7.0 VideoParser.getSrcByPlayerIdFromConfig）
    static let threeStepMap: [String: String] = [
        "pp": "src3", "madou": "src4", "douban": "src5", "juzi": "src6",
        "shanju": "src8", "ningmeng": "src9", "shizi": "src10",
        "paopao": "src11", "leidian": "src12", "dle": "src13",
        "nnzy1": "src14", "nnzy2": "src15", "nnzy3": "src16", "nnzy4": "src17",
        "nnzy5": "src18", "nnzy6": "src19", "nnzy7": "src20",
    ]

    init() { loadFallback() }

    func loadIfNeeded() async {
        lock.lock()
        let already = loaded
        let task = loadingTask
        lock.unlock()
        if already { return }
        if let task { await task.value; return }
        let t = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await APIClient.shared.rawGet(path: "config", query: [:])
                self.mergeFromJSON(data)
                self.lock.lock(); self.loaded = true; self.lock.unlock()
            } catch {
                // 拉取失败仍使用内置兜底表
                self.lock.lock(); self.loaded = true; self.lock.unlock()
            }
        }
        lock.lock(); loadingTask = t; lock.unlock()
        await t.value
    }

    private func mergeFromJSON(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var p: [String: ParserEntry] = [:]
        if let arr = obj["parser"] as? [[String: Any]] {
            for e in arr {
                guard let d = try? JSONSerialization.data(withJSONObject: e),
                      let pe = try? JSONDecoder().decode(ParserEntry.self, from: d),
                      let id = pe.playerId else { continue }
                p[id] = pe
            }
        }
        var s: [String: SrcEntry] = [:]
        for (k, v) in obj where k.hasPrefix("src") {
            guard let d = try? JSONSerialization.data(withJSONObject: v),
                  let se = try? JSONDecoder().decode(SrcEntry.self, from: d) else { continue }
            s[k] = se
        }
        lock.lock()
        if !p.isEmpty { parsers = p }
        if !s.isEmpty { srcs.merge(s) { _, new in new } }
        lock.unlock()
    }

    // 内置兜底表 = 2026-12-31 实测 /config 全量快照（服务端不可达时保证可用）
    private func loadFallback() {
        let UA = { @Sendable (v: String) in [HeaderKV(key: "User-Agent", value: v)] }
        let EDGE = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/92.0.4515.131 Safari/537.36 Edg/92.0.902.67"
        let entries: [ParserEntry] = [
            ParserEntry(playerId: "xm3u8", url: "http://ccs.js.tt.didian.site/jx/xc.php?url=%s", url2: "http://ccs.js.tt.didian.site/jx/xcjson.php?url=%s", enable: 0, headers: UA("Mozi"), playerName: "星期资源"),
            ParserEntry(playerId: "hema", url: "http://ccs.js.tt.didian.site/jx/xc.php?url=%s", enable: 0, headers: UA("Mozi"), playerName: "河马资源"),
            ParserEntry(playerId: "jm3u8", url: "http://82.156.24.206:12345/jx/jx.php?url=%s", enable: 1, headers: UA("ttplayer(version:2.10.106.204-tob-lls-share-vc2,appId:497623,os:Android,traceId:1694916490105T46128,appSessionId:LTM1Mjg4NTMyMzE2OTQ5MTU5MzUzNDI=,tag:ZJ)"), playerName: "人人资源"),
            ParserEntry(playerId: "hm3u8", url: "http://82.156.24.206:12345/jx/jx.php?url=%s", enable: 1, headers: UA("ttplayer(version:2.10.106.204-tob-lls-share-vc2,appId:497623,os:Android,traceId:1694916490105T46128,appSessionId:LTM1Mjg4NTMyMzE2OTQ5MTU5MzUzNDI=,tag:ZJ)"), playerName: "人人资源"),
            ParserEntry(playerId: "meiju", url: "http://82.156.24.206:12345/jx/jxm.php?url=%s", enable: 1, playerName: "热舞资源"),
            ParserEntry(playerId: "yunbo", url: "http://91.110.167.179:6100/jx/app.php?url=%s", enable: 1),
            ParserEntry(playerId: "xm", url: "http://152.136.196.209:12345/jx/xm.php?url=%s", enable: 1, playerName: "星期资源"),
            ParserEntry(playerId: "huagu", url: "http://152.136.196.209:12345/jx/jxh.php?url=%s", enable: 1, playerName: "星期线路"),
            ParserEntry(playerId: "xhs", url: "http://152.136.181.200:5500/jx/xhs.php?id=%s", enable: 1),
            ParserEntry(playerId: "bl", url: "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=bl&id=%s", enable: 1, playerName: "芭乐资源"),
            ParserEntry(playerId: "xrk", url: "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=xrk&id=%s", enable: 1, playerName: "向日葵资源"),
            ParserEntry(playerId: "sg", url: "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=sg&id=%s", enable: 1, playerName: "丝瓜资源"),
            ParserEntry(playerId: "cm", url: "http://ccs.js.hh.gzbaoxian.com/jx/ouligei.php?z=cm&id=%s", enable: 1, playerName: "草莓资源"),
            ParserEntry(playerId: "madou", url: "http://154.8.141.13:5200/jx/jx.php?id=%s", enable: 1, headers: UA("m3u8"), playerName: "麻豆视频"),
            ParserEntry(playerId: "pp", url: "http://ccs.js.yy.028ncf.cn/jx/ss.php?id=%s", enable: 1, headers: UA("nnsp"), playerName: "星期视频"),
            ParserEntry(playerId: "xj", url: "http://82.156.24.206:12345/jx/xj22.php?id=%s", enable: 1, playerName: "香蕉资源"),
            ParserEntry(playerId: "ffzy", url: "http://91.110.167.179:6100/jx/ff.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "菲菲资源"),
            ParserEntry(playerId: "bfzy", url: "http://49.232.251.44:894/jx/bf.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "暴风资源"),
            ParserEntry(playerId: "jszy", url: "http://91.110.167.179:6100/jx/jszy.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "极速资源"),
            ParserEntry(playerId: "snzy", url: "http://49.232.251.44:894/jx/sn.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "索尼资源"),
            ParserEntry(playerId: "thzy", url: "http://91.110.167.179:856/jx/thz.php?id=%s", enable: 1, headers: UA(EDGE), playerName: "桃花资源"),
            ParserEntry(playerId: "jyzy", url: "http://91.110.167.179:6100/jx/js.php?url=%s", enable: 1, playerName: "金鹰资源"),
            ParserEntry(playerId: "kkzy", url: "http://91.110.167.179:6100/jx/ff.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "豪华资源"),
            ParserEntry(playerId: "tkzy", url: "http://91.110.167.179:6100/jx/ff.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "天空资源"),
            ParserEntry(playerId: "lzzy", url: "http://91.110.167.179:6100/jx/ff.php?url=%s", enable: 1, headers: UA(EDGE), playerName: "量子资源"),
            ParserEntry(playerId: "djzy", url: "http://82.156.24.206:12345/jx/dj.php?url=%s", enable: 1, playerName: "星期短剧"),
            ParserEntry(playerId: "qyzy", url: "http://91.110.167.179:6100/jx/qy.php?url=%s", enable: 1, playerName: "星期短剧"),
            ParserEntry(playerId: "douban", url: "http://91.110.167.179:6100/jx/db.php?url=%s", enable: 1, playerName: "预告片"),
            ParserEntry(playerId: "juzi", url: "http://91.110.167.179:6100/jx/db.php?url=%s", enable: 1, playerName: "橘子"),
            ParserEntry(playerId: "jzzy", url: "http://154.8.141.13:5560/jx/ht.php?url=%s", enable: 1),
            ParserEntry(playerId: "hmjc", url: "http://154.8.141.13:5560/jx/dj.php?url=%s", enable: 1),
            ParserEntry(playerId: "zbjx", url: "http://192.144.141.22/jx/migu.php?id=%s", enable: 1, headers: UA(EDGE)),
            ParserEntry(playerId: "bddj", url: "http://82.156.24.206:12345/jx/bddj.php?id=%s", enable: 1),
            ParserEntry(playerId: "qmdj", url: "http://82.156.24.206:12345/jx/qmdj.php?id=%s", enable: 1),
            ParserEntry(playerId: "91gc", url: "http://91.110.167.179:6100/jx/wy.php?id=%s", enable: 1),
            ParserEntry(playerId: "dle", url: "http://91.110.167.179:856/jx/dlejx.php?id=%s", enable: 1),
        ]
        var pmap: [String: ParserEntry] = [:]
        for e in entries { pmap[e.playerId ?? ""] = e }
        parsers = pmap

        srcs = [
            "src3": SrcEntry(yUrl: "http://116.211.150.40:5600/bb/jx.php?id=", eUrl: "http://116.211.150.40:5600/bb/jx2.php", sUrl: "http://116.211.150.40:5600/bb/jx3.php", enable: 0),
            "src4": SrcEntry(yUrl: "http://116.211.150.40:5231/cg/jx.php?id=", eUrl: "http://116.211.150.40:5231/cg/jx2.php", sUrl: "http://116.211.150.40:5231/cg/jx3.php", enable: 1),
            "src5": SrcEntry(yUrl: "http://192.144.141.22:12345/cs/db.php?id=", eUrl: "http://192.144.141.22:12345/cs/db2.php", sUrl: "http://192.144.141.22:12345/cs/db3.php", enable: 1),
            "src6": SrcEntry(yUrl: "http://116.211.150.40:856/qianduan/jz.php?id=", eUrl: "http://116.211.150.40:856/qianduan/jz2.php", sUrl: "http://116.211.150.40:856/qianduan/jz3.php", enable: 0),
            "src8": SrcEntry(yUrl: "http://116.211.150.40:856/jx/sj.php?id=", eUrl: "http://116.211.150.40:856/jx/sj2.php", sUrl: "http://116.211.150.40:856/jx/sj3.php", enable: 1),
            "src9": SrcEntry(yUrl: "http://116.211.150.40:856/jx/nm.php?id=", eUrl: "http://116.211.150.40:856/jx/nm2.php", sUrl: "http://116.211.150.40:856/jx/nm3.php", enable: 1),
            "src10": SrcEntry(yUrl: "http://116.211.150.40:856/newzhenxiang/jx.php?id=", eUrl: "http://116.211.150.40:856/newzhenxiang/jx2.php", sUrl: "http://116.211.150.40:856/newzhenxiang/jx3.php", enable: 0),
            "src11": SrcEntry(yUrl: "http://116.211.150.40:856/duanju/dj.php?id=", eUrl: "http://116.211.150.40:856/duanju/dj2.php", sUrl: "http://116.211.150.40:856/duanju/dj3.php", enable: 1),
            "src12": SrcEntry(yUrl: "http://91.110.167.178:199/mg/jx.php?id=", eUrl: "http://91.110.167.178:199/mg/jx2.php", sUrl: "http://91.110.167.178:199/mg/jx3.php", enable: 1),
            "src13": SrcEntry(yUrl: "http://91.110.167.178:856/dljx/jx.php?id=", eUrl: "http://91.110.167.178:856/dljx/jx2.php", sUrl: "http://91.110.167.178:856/dljx/jx3.php", enable: 1),
            "src14": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src15": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src16": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src17": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src18": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src19": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
            "src20": SrcEntry(yUrl: "http://116.211.150.40:856/mg/jx.php?id=", eUrl: "http://116.211.150.40:856/mg/jx2.php", sUrl: "http://116.211.150.40:856/mg/jx3.php", enable: 1),
        ]
    }
}

// MARK: - 文本清洗（与安卓版 TxtFilter 一致）

enum Txt {
    static func clean(_ s: String?) -> String {
        guard let s else { return "" }
        return s.replacingOccurrences(of: "牛牛", with: "星期")
    }
}

// MARK: - 播放解析（对齐安卓 VideoParser 全流程）

/// 解析结果：url 为可播地址；keymp4Key 非 nil 表示该地址是 CENC 加密 mp4（需 KeyMp4Decryptor 解密后播放）
struct ResolvedMedia {
    let url: URL
    let headers: [String: String]
    let keymp4Key: String?
}

enum PlayResolver {

    static func isDirect(_ url: String) -> Bool {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.hasPrefix("http://") || t.hasPrefix("https://")
    }

    /// 线路可用性过滤（对齐安卓 filterVideoBeanSource：enable=0 的死线路直接不展示）
    static func filterSources(_ sources: [VodSource]?) async -> [VodSource] {
        guard let sources else { return [] }
        await PlayConfig.shared.loadIfNeeded()
        return sources.filter { s in
            guard let pid = s.playerId, !pid.isEmpty else { return false }
            let eps = s.episodes ?? []
            if eps.isEmpty { return false }
            // 全部为直链（m3u8/mp4 页面地址）→ 保留
            let allDirect = eps.allSatisfy { ep in
                let u = ep.url?.removingPercentEncoding ?? (ep.url ?? "")
                return isDirect(u)
            }
            if allDirect { return true }
            // 三步源：src enable==1 且 yUrl 非空
            if let key = PlayConfig.threeStepMap[pid], let src = PlayConfig.shared.srcs[key] {
                return (src.enable == 1) && !(src.yUrl ?? "").isEmpty
            }
            // 普通解析：parser enable==1 且模板非空（对齐安卓 cond_9）
            if let p = PlayConfig.shared.parsers[pid] {
                return p.enable == 1 && !((p.url ?? "").isEmpty && (p.url2 ?? "").isEmpty)
            }
            return false
        }
    }

    /// 线路显示名（优先服务端 player_name）
    static func displayName(_ playerId: String) -> String {
        return PlayConfig.shared.parsers[playerId]?.playerName ?? playerId
    }

    /// 解析成可直接播放的媒体 + 播放请求头；失败抛错
    static func resolve(playerId: String, raw: String) async throws -> ResolvedMedia {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if isDirect(decoded) {
            guard let u = URL(string: decoded) else { throw APIError(message: "播放地址无效") }
            return ResolvedMedia(url: u, headers: [:], keymp4Key: nil)
        }
        await PlayConfig.shared.loadIfNeeded()
        let parser = PlayConfig.shared.parsers[playerId]

        // no_parse_rule：episode url 命中规则（如 ".mp4,.m3u8"）即视为直链，不送解析（对齐安卓 fitNoParse）
        if let rule = parser?.noParseRule, !rule.isEmpty {
            let hit = rule.split(separator: ",").contains { seg in
                let tok = seg.trimmingCharacters(in: .whitespaces)
                return !tok.isEmpty && decoded.contains(tok)
            }
            if hit {
                var cand = decoded
                if cand.hasPrefix("//") { cand = "https:" + cand }
                if let u = URL(string: cand),
                   let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    return ResolvedMedia(url: u, headers: headerMap(parser?.headers), keymp4Key: nil)
                }
            }
        }

        var lastError: Error = APIError(message: "线路解析失败，请换一条线路")

        // 三步源：yUrl + 原始 url（对齐安卓 c.q，不追加 type）
        if let key = PlayConfig.threeStepMap[playerId], let src = PlayConfig.shared.srcs[key], src.enable == 1, let yUrl = src.yUrl, !yUrl.isEmpty {
            do { return try await fetchParse(yUrl + decoded, headers: [:], appendType: false) }
            catch { lastError = error }
        }

        // 普通 parser：url 模板优先，失败回退 url2（对齐安卓 parseNormalUrl 备用通道）
        if let p = parser, p.enable == 1 {
            let hs = headerMap(p.headers)
            let hs2 = headerMap(p.headers2)
            if let u = p.url, !u.isEmpty {
                do { return try await fetchParse(u, param: decoded, headers: hs, appendType: true) }
                catch { lastError = error }
            }
            if let u2 = p.url2, !u2.isEmpty {
                do { return try await fetchParse(u2, param: decoded, headers: hs2.isEmpty ? hs : hs2, appendType: true) }
                catch { lastError = error }
            }
        }
        throw lastError
    }

    private static func headerMap(_ list: [HeaderKV]?) -> [String: String] {
        var m: [String: String] = [:]
        for h in list ?? [] {
            if let k = h.key, !k.isEmpty { m[k] = h.value ?? "" }
        }
        return m
    }

    /// 解析请求（带重试）：短剧解析接口偶发超时/网络错误时自动再试一次
    /// 但返回空 url / 缺密钥属于服务端确定没给片源（重试多少次都一样）→ 立即失败，别让用户白等第二轮
    private static func fetchParse(_ tpl: String, param: String? = nil, headers: [String: String], appendType: Bool) async throws -> ResolvedMedia {
        var lastError: Error = APIError(message: "线路暂无片源，请换一条线路")
        for attempt in 0..<2 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            do {
                return try await fetchParseOnce(tpl, param: param, headers: headers, appendType: appendType)
            } catch {
                lastError = error
                let msg = (error as? APIError)?.message ?? ""
                if msg.contains("暂无片源") || msg.contains("缺少密钥") { break }
            }
        }
        throw lastError
    }

    /// 请求解析接口：模板 %s ← 整个 episodes url（对齐安卓 String.format(parser.url, url)）
    private static func fetchParseOnce(_ tpl: String, param: String? = nil, headers: [String: String], appendType: Bool) async throws -> ResolvedMedia {
        var raw = tpl
        if let param { raw = tpl.replacingOccurrences(of: "%s", with: param) }
        if appendType && !raw.lowercased().contains("type=") {
            raw += raw.contains("?") ? "&type=xiazai" : "?type=xiazai"
        }
        guard let u = URL(string: raw) else { throw APIError(message: "线路地址无效") }

        var req = URLRequest(url: u)
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if headers["User-Agent"] == nil {
            req.setValue("Mozilla/5.0 (Linux; Android 12; Redmi K30) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36", forHTTPHeaderField: "User-Agent")
        }
        req.setValue("*/*", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "线路响应错误(\(http.statusCode))")
        }
        let text = String(decoding: data, as: UTF8.self)

        // 1) 明文 JSON 直接用；2) 否则按安卓 q3/c$b 规则 AES 解密：key = path?query 前 16 字符
        var body = text
        if decryptKey(for: u) != nil, parseResp(from: text)?.url == nil {
            if let key = decryptKey(for: u), let plain = AES.decrypt(base64Body: data, key: key) {
                body = String(decoding: plain, as: UTF8.self)
            }
        }

        // 解析响应
        if let r = parseResp(from: body), let urlStr = r.url, !urlStr.isEmpty {
            let playHeaders = parseHeaderString(r.headers ?? "")
            if let pu = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
                let isKeymp4 = (r.type ?? "").lowercased() == "keymp4"
                let key = (r.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if isKeymp4 && key.isEmpty {
                    throw APIError(message: "加密片源缺少密钥，请重试或换一条线路")
                }
                return ResolvedMedia(url: pu, headers: playHeaders, keymp4Key: isKeymp4 ? key : nil)
            }
        }
        // 兜底：从解密后的文本里正则提取直链
        if let found = extractStreamURL(from: body) {
            return ResolvedMedia(url: found, headers: [:], keymp4Key: nil)
        }
        throw APIError(message: "线路暂无片源，请换一条线路")
    }

    /// 对齐安卓 q3/c$b：key = URI.getPath() + "?" + Uri.encode(query, "-![.:/,%?&=]")，取前 16 字符
    static func decryptKey(for url: URL) -> String? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var key = comps.path
        if let q = comps.query, !q.isEmpty {
            key += "?" + androidUriEncode(q, allow: "-![.:/,%?&=]")
        }
        return key
    }

    /// 复刻 android.net.Uri.encode(allow)：仅保留 ASCII 未保留字符与 allow 列表，其余按 UTF-8 逐字节 %XX 大写转义
    static func androidUriEncode(_ s: String, allow: String) -> String {
        let ascii = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
        let allowedSet = CharacterSet(charactersIn: ascii + "_-!.~'()*").union(.init(charactersIn: allow))
        var out = ""
        for scalar in s.unicodeScalars {
            if allowedSet.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                for b in String(scalar).data(using: .utf8) ?? Data() {
                    out += String(format: "%%%02X", b)
                }
            }
        }
        return out
    }

    private static func parseResp(from text: String) -> ParseResp? {
        guard let d = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) as? [String: Any],
              obj["url"] != nil || obj["data"] != nil else { return nil }
        let urlVal = (obj["url"] as? String) ?? ((obj["data"] as? [String: Any])?["url"] as? String)
        let hs = (obj["headers"] as? String) ?? ""
        let tp = (obj["type"] as? String) ?? ""
        let ky = (obj["key"] as? String) ?? ""
        return ParseResp(code: obj["code"] as? String, type: tp, key: ky, url: urlVal, headers: hs)
    }

    /// 复刻安卓 parseHeaderString：兼容 JSON / k=v,k=v / k=v&k=v / k=v;k=v
    static func parseHeaderString(_ s: String) -> [String: String] {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return [:] }
        var out: [String: String] = [:]
        if let d = t.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            for (k, v) in obj { out[k] = "\(v)" }
            return out
        }
        let pairs = t.split(whereSeparator: { $0 == "," || $0 == "&" || $0 == ";" || $0 == "\n" })
        for p in pairs {
            let kv = p.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if kv.count == 2 {
                out[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }

    /// 从响应文本提取可播直链：先 JSON 深度找 url 字段，再正则兜底
    static func extractStreamURL(from text: String) -> URL? {
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let u = deepFindStreamURL(obj) { return URL(string: u) }
        }
        // base64 内嵌（JSON.parse(atob('...')) 场景）
        if let re = try? NSRegularExpression(pattern: #"atob\('([A-Za-z0-9+/=]+)'\)"#),
           let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            let ns = text as NSString
            let b64 = ns.substring(with: m.range(at: 1))
            if let d = Data(base64Encoded: b64), let s = String(data: d, encoding: .utf8),
               let u = deepFindStreamURLInText(s) { return u }
        }
        return deepFindStreamURLInText(text)
    }

    private static func deepFindStreamURLInText(_ text: String) -> URL? {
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
            for key in ["url", "play_url", "playUrl", "vurl", "link", "source", "data", "list", "info"] {
                if let v = dict[key], let s = deepFindStreamURL(v, depth: depth + 1) { return s }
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
}
