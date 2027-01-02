import SwiftUI
import UIKit
import CommonCrypto
import CryptoKit

// MARK: - 封面规则（对齐牛牛视频 1.7.0 的 /images/poster-rules 拦截逻辑）
// 福利/传媒/吃瓜/午夜/AI短剧/滴滴/嗒嗒 等栏目的封面不是普通图片直链：
// 原始 host 是“标记 host”（如 www.91gc.com、www.dle.com…），需要按服务端下发的规则
//   1) 把域名改写为 origin（+ 原 path/query，部分需带规则指定的 UA）
//   2) 按 mode 解码：rewrite_only / xor_100 / aes_raw / aes_base64 / aes_filename_md5
// 才能拿到真实海报；直接请求原地址要么连不上、要么拿到密文（此前只能显示本地花字占位）。

struct PosterRule: Codable {
    let marker: String
    let origin: String
    let mode: String
    let key: String?
    let iv: String?
    let userAgent: String?

    enum CodingKeys: String, CodingKey {
        case marker, origin, mode, key, iv
        case userAgent = "user_agent"
    }
}

struct PosterRulesData: Codable {
    let version: String?
    let rules: [PosterRule]?
}

final class PosterRuleStore {
    static let shared = PosterRuleStore()
    private let lock = NSLock()
    private var map: [String: PosterRule] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadedRemote = false
    private let cacheKey = "posterRulesJSON_v1"

    private init() {
        if let d = UserDefaults.standard.data(forKey: cacheKey),
           let data = try? JSONDecoder().decode(PosterDataBox.self, from: d),
           let rs = data.rules, !rs.isEmpty {
            apply(rs)
        }
        if map.isEmpty { apply(Self.builtinRules) }
    }

    /// 从缓存解码（保存的是 PosterRulesData 本体）
    private struct PosterDataBox: Codable { let version: String?; let rules: [PosterRule]? }

    func rule(for url: URL) -> PosterRule? {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let r = map[host] { return r }
        if host.hasPrefix("www.") { return map[String(host.dropFirst(4))] }
        return map["www." + host]
    }

    /// 每个进程只拉一次服务端规则；失败时用内置兜底
    func ensureLoaded() async {
        if loadedRemote { return }
        if let t = loadTask { await t.value; return }
        let t = Task { [weak self] in
            do {
                let data = try await APIClient.shared.get(PosterRulesData.self, path: "images/poster-rules", query: [:])
                if let rs = data.rules, !rs.isEmpty {
                    self?.apply(rs)
                    if let enc = try? JSONEncoder().encode(data) {
                        UserDefaults.standard.set(enc, forKey: "posterRulesJSON_v1")
                    }
                }
            } catch { }
            self?.loadedRemote = true
            self?.loadTask = nil
        }
        loadTask = t
        await t.value
    }

    private func apply(_ rules: [PosterRule]) {
        lock.lock()
        for r in rules where !r.marker.isEmpty { map[r.marker.lowercased()] = r }
        lock.unlock()
    }

    /// origin + 原始 encodedPath + 原始 encodedQuery（对齐 n4.e.n）
    static func rewrittenURL(_ url: URL, rule: PosterRule) -> URL? {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = comps?.percentEncodedPath ?? url.path
        let q = comps?.percentEncodedQuery
        var base = rule.origin
        while base.hasSuffix("/") { base.removeLast() }
        var s = base + (path.hasPrefix("/") ? path : "/" + path)
        if let q, !q.isEmpty { s += "?" + q }
        return URL(string: s)
    }

    // 内置兜底：2027-01-01 实测 /images/poster-rules 快照
    static let builtinRules: [PosterRule] = [
        PosterRule(marker: "www.91gc.com", origin: "https://mg00gx.xmyuen.com", mode: "aes_base64",
                   key: "gFzviOY0zOxVq1cu", iv: "ZmA0Osl677UdSrl0", userAgent: nil),
        PosterRule(marker: "www.dle.com", origin: "https://fwtnvtxbqkcr.asigoo.com", mode: "xor_100",
                   key: "2020-zq3-888", iv: nil,
                   userAgent: "Dalvik/2.1.0 (Linux; U; Android 10; NX659J Build/QKQ1.200405.002)"),
        PosterRule(marker: "www.hgai.com", origin: "https://new2.bnghgs.cn", mode: "aes_raw",
                   key: "f5d965df75336270", iv: "97b60394abc2fbe1",
                   userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 Edg/142.0.0.0"),
        PosterRule(marker: "www.hsck.com", origin: "https://23.225.11.173:8443", mode: "rewrite_only",
                   key: nil, iv: nil,
                   userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 Edg/142.0.0.0"),
        PosterRule(marker: "www.mgsp.com", origin: "https://biii.winitss.cn", mode: "aes_filename_md5",
                   key: nil, iv: nil, userAgent: "Dalvik/2.1.0"),
        PosterRule(marker: "www.ppcg.com", origin: "https://pic.ollkqg.cn", mode: "aes_raw",
                   key: "f5d965df75336270", iv: "97b60394abc2fbe1",
                   userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36 Edg/142.0.0.0"),
        PosterRule(marker: "www.xjimg.com", origin: "http://91.110.167.178:5613", mode: "rewrite_only",
                   key: nil, iv: nil, userAgent: "Dart/3.4 (dart:io)"),
        PosterRule(marker: "www.newwy.com", origin: "https://js.byznzb.com", mode: "aes_ecb_base64",
                   key: "976f97d638360cde", iv: nil, userAgent: nil),
        PosterRule(marker: "www.hongtao.com", origin: "https://jjd2bn0mibyte-v2.elbylz.cn", mode: "xor_0x88",
                   key: nil, iv: nil, userAgent: "Dart/3.8 (dart:io)"),
    ]
}

enum PosterRuleDecoder {
    static func isImage(_ d: Data) -> Bool {
        guard d.count >= 12 else { return false }
        let b = [UInt8](d.prefix(12))
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return true } // PNG
        if b[0] == 0xFF && b[1] == 0xD8 { return true }                                  // JPEG
        if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return true }                  // GIF
        if b[0] == 0x42 && b[1] == 0x4D { return true }                                  // BMP
        if b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 { return true }  // RIFF/WebP
        if b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 { return true }  // ftyp/avif
        return false
    }

    /// 解码规则响应字节；path 为原始 URL 的 path（aes_filename_md5 取文件名用）
    static func decode(_ data: Data, path: String, rule: PosterRule) -> Data? {
        if isImage(data) { return data }
        let mode = rule.mode.lowercased()
        switch mode {
        case "rewrite_only":
            return data
        case "xor_100":
            guard let k = rule.key?.data(using: .utf8), !k.isEmpty else { return nil }
            let out = xorFirst100(data, key: k)
            return isImage(out) ? out : nil
        case "aes_raw", "aes_base64":
            guard let k = rule.key?.data(using: .utf8), let iv = rule.iv?.data(using: .utf8),
                  let dec = aesCBCDecrypt(data, key: k, iv: iv) else { return nil }
            var out = dec
            if mode == "aes_base64" {
                // 解密结果是 base64 文本，再解一次才是图片字节
                let text = String(decoding: dec, as: UTF8.self)
                    .replacingOccurrences(of: "\n", with: "")
                    .replacingOccurrences(of: "\r", with: "")
                    .trimmingCharacters(in: .whitespaces)
                guard let b = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) else { return nil }
                out = b
            }
            return isImage(out) ? out : nil
        case "aes_ecb_base64":
            // 响应是 base64 文本 → base64 解码 → AES-ECB 解密 → 得到 data URI（data:image/...;base64,...）或图片本身
            guard let k = rule.key?.data(using: .utf8), k.count == kCCKeySizeAES128 else { return nil }
            var body = data
            if !isImage(data), let text = String(data: data, encoding: .utf8) {
                let clean = text.filter { !$0.isWhitespace }
                if let b = Data(base64Encoded: clean, options: [.ignoreUnknownCharacters]), !b.isEmpty {
                    body = b
                }
            }
            guard let dec = aesECBDecrypt(body, key: k) else { return nil }
            if isImage(dec) { return dec }
            let s = String(decoding: dec, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            var b64 = s
            if s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") {
                b64 = String(s[s.index(after: comma)...])
            }
            let clean = b64.filter { !$0.isWhitespace }
            if let b = Data(base64Encoded: clean, options: [.ignoreUnknownCharacters]), isImage(b) {
                return b
            }
            return nil
        case "xor_0x88":
            // 整段或前 0x88 字节与 0x88 异或（两种写法都试，解出图片即采纳）
            let all = Data(data.map { $0 ^ 0x88 })
            if isImage(all) { return all }
            var head = [UInt8](data)
            let n = min(0x88, head.count)
            for i in 0..<n { head[i] ^= 0x88 }
            let hd = Data(head)
            return isImage(hd) ? hd : nil
        case "aes_filename_md5":
            // 文件名（去扩展名）的 MD5 同时当 key 与 iv
            let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            guard !base.isEmpty else { return nil }
            let md5 = Data(Insecure.MD5.hash(data: Data(base.utf8)))
            guard let dec = aesCBCDecrypt(data, key: md5, iv: md5) else { return nil }
            return isImage(dec) ? dec : nil
        default:
            return nil
        }
    }

    private static func xorFirst100(_ data: Data, key: Data) -> Data {
        var out = data
        let kb = [UInt8](key)
        let n = min(100, out.count)
        out.withUnsafeMutableBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<n { p[i] ^= kb[i % kb.count] }
        }
        return out
    }

    private static func aesECBDecrypt(_ data: Data, key: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, !data.isEmpty,
              data.count % kCCBlockSizeAES128 == 0 else { return nil }
        let outLen = data.count + kCCBlockSizeAES128
        var out = Data(count: outLen)
        var moved = 0
        let st = out.withUnsafeMutableBytes { ob in
            data.withUnsafeBytes { db in
                key.withUnsafeBytes { kb in
                    CCCrypt(CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            kb.baseAddress, kCCKeySizeAES128,
                            nil,
                            db.baseAddress, data.count,
                            ob.baseAddress, outLen,
                            &moved)
                }
            }
        }
        guard st == kCCSuccess, moved > 0 else { return nil }
        return out.prefix(moved)
    }

    private static func aesCBCDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCKeySizeAES128,
              !data.isEmpty, data.count % kCCBlockSizeAES128 == 0 else { return nil }
        let outLen = data.count + kCCBlockSizeAES128
        var out = Data(count: outLen)
        var moved = 0
        let st = out.withUnsafeMutableBytes { ob in
            data.withUnsafeBytes { db in
                key.withUnsafeBytes { kb in
                    iv.withUnsafeBytes { ib in
                        CCCrypt(CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                kb.baseAddress, kCCKeySizeAES128,
                                ib.baseAddress,
                                db.baseAddress, data.count,
                                ob.baseAddress, outLen,
                                &moved)
                    }
                }
            }
        }
        guard st == kCCSuccess, moved > 0 else { return nil }
        return out.prefix(moved)
    }
}

// MARK: - 海报加载器（自定义 URLSession：规则图床解码、多 UA 回退、http→https 升级、自动重试、内存缓存）
// 服务端图源可能整批死链 → 失败时降级为本地花字封面

final class PosterImageCache {
    static let shared = PosterImageCache()
    private let cache = NSCache<NSURL, UIImage>()
    private init() { cache.countLimit = 300 }

    func get(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }
    func set(_ url: URL, _ img: UIImage) { cache.setObject(img, forKey: url as NSURL) }
    func clear() { cache.removeAllObjects() }
}

struct PosterImage: View {
    let urlString: String?
    var placeholderText: String? = nil
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Rectangle().fill(fallbackColor)
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                // 封面缺失/服务端占位图 → 本地生成的花字封面（不再显示「封面暂时失效」白图）
                TextPoster(title: placeholderText ?? "")
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .onAppear { startLoad() }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
        .onChange(of: attempt) { _ in startLoad() }
    }

    // 按名称首字生成稳定的暗色占位底色
    private var fallbackColor: Color {
        let seed = placeholderText?.unicodeScalars.first?.value ?? 7
        return Color(hue: Double(seed % 360) / 360.0, saturation: 0.55, brightness: 0.32)
    }

    private func startLoad() {
        guard image == nil, !failed else { return }
        loadTask?.cancel()
        let gen = attempt
        loadTask = Task { await load(gen: gen) }
    }

    private func load(gen: Int) async {
        let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // 空地址直接本地花字；有地址一律尝试下载（CDN 路径里的 aigc_biz_no_login 只是命名，实际就是真封面）
        guard !raw.isEmpty else { failed = true; return }

        // 候选：原样 + http→https 升级
        var candidates = [raw]
        if raw.lowercased().hasPrefix("http://") {
            candidates.append(raw.replacingOccurrences(of: "http://", with: "https://"))
        }

        // 缓存命中
        for c in candidates {
            if let url = URL(string: c), let hit = PosterImageCache.shared.get(url) {
                image = hit
                return
            }
        }

        image = nil
        failed = false

        // 1) 规则图床（牛牛 1.7.0 同款）：先按 /images/poster-rules 改写域名并解码
        //    覆盖 福利/传媒/吃瓜/午夜/AI短剧/滴滴/嗒嗒 等栏目封面
        await PosterRuleStore.shared.ensureLoaded()
        for c in candidates {
            if Task.isCancelled { return }
            guard let orig = URL(string: c), let rule = PosterRuleStore.shared.rule(for: orig) else { continue }
            guard let target = PosterRuleStore.rewrittenURL(orig, rule: rule) else { continue }
            var req = URLRequest(url: target)
            req.timeoutInterval = 20
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            if let ua = rule.userAgent, !ua.isEmpty {
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let decoded = PosterRuleDecoder.decode(data, path: orig.path, rule: rule),
                   let img = UIImage(data: decoded) {
                    PosterImageCache.shared.set(orig, img)
                    if gen == attempt { self.image = img }
                    return
                }
            } catch {
                if Task.isCancelled { return }
            }
        }

        // 2) 普通图床：UA 顺序先安卓 okhttp（部分图床只放行移动 App UA），再 iOS 浏览器 UA
        let agents: [String?] = [
            "okhttp/4.9.0",
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            nil,
        ]

        for c in candidates {
            guard let url = URL(string: c) else { continue }
            for ua in agents {
                if Task.isCancelled { return }
                var req = URLRequest(url: url)
                req.timeoutInterval = 20
                req.setValue("image/*,*/*", forHTTPHeaderField: "Accept")
                if let ua { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                       let img = UIImage(data: data) {
                        PosterImageCache.shared.set(url, img)
                        if gen == attempt { self.image = img }
                        return
                    }
                } catch {
                    if Task.isCancelled { return }
                }
            }
            // 带 Referer 兜底（部分图床校验来源）
            if Task.isCancelled { return }
            if let url = URL(string: c) {
                var req = URLRequest(url: url)
                req.timeoutInterval = 20
                req.setValue("okhttp/4.9.0", forHTTPHeaderField: "User-Agent")
                req.setValue("https://nn.123xiangshang.com:35620/", forHTTPHeaderField: "Referer")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let img = UIImage(data: data) {
                    PosterImageCache.shared.set(url, img)
                    if gen == attempt { self.image = img }
                    return
                }
            }
        }

        if gen == attempt { failed = true }
    }
}

// MARK: - 文字花字封面（无真实海报时本地生成：随标题配色稳定，不依赖网络）

struct TextPoster: View {
    let title: String

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let seed = t.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            let hue = Double(seed % 360) / 360.0
            let short = Self.headline(from: t)

            ZStack {
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.62, brightness: 0.56),
                        Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1.0), saturation: 0.72, brightness: 0.28),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing)

                // 右上角装饰光斑，避免纯色单调
                Circle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: max(w, h) * 0.9)
                    .offset(x: w * 0.38, y: -h * 0.34)
                Circle()
                    .fill(Color.black.opacity(0.12))
                    .frame(width: max(w, h) * 0.7)
                    .offset(x: -w * 0.36, y: h * 0.42)

                if t.isEmpty {
                    Image(systemName: "film")
                        .font(.system(size: min(w, h) * 0.28))
                        .foregroundColor(.white.opacity(0.55))
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        if !short.isEmpty {
                            Text(short)
                                .font(.system(size: max(12, min(w, h) * 0.20), weight: .heavy))
                                .foregroundColor(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        }
                        if h >= 110 {
                            Text(t)
                                .font(.system(size: max(9, min(w, h) * 0.085), weight: .medium))
                                .foregroundColor(.white.opacity(0.85))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(max(6, min(w, h) * 0.085))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
    }

    /// 摘要大字：去掉常见前后缀与标点，最多 6 个字
    private static func headline(from t: String) -> String {
        var s = t
        for sep in ["-", "－", "—", "_", "｜", "|", "：", ":"] {
            if let r = s.range(of: sep), s.distance(from: s.startIndex, to: r.lowerBound) >= 2 {
                s = String(s[..<r.lowerBound])
                break
            }
        }
        let cleaned = s.filter { !"「」『』【】《》()（）!！?？.,，。… ".contains($0) }
        return String(cleaned.prefix(6))
    }
}

// MARK: - 通用封面卡

struct VodCard: View {
    let item: VodItem
    var width: CGFloat = 110
    /// 网格场景：宽度撑满所在列（列宽由 LazyVGrid 自适应决定），热区与视觉完全一致（v0.3.7）
    var stretch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            posterView
            Text(Txt.clean(item.vodName))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
            if let s = item.vodScore, !s.isEmpty {
                Text("★ \(s)").font(.system(size: 11)).foregroundColor(.orange)
            }
        }
        .frame(maxWidth: stretch ? .infinity : nil)
        .frame(width: stretch ? nil : width)
    }

    /// 封面：stretch 时用 GeometryReader 取网格实际列宽，PosterImage 仍走固定宽度路径，
    /// 彻底避免 scaledToFill 溢出格子互相叠盖（v0.3.7 引入、v0.3.8 修复）
    private var posterView: some View {
        GeometryReader { geo in
            let w = stretch ? geo.size.width : width
            PosterImage(urlString: item.vodPic, placeholderText: item.vodName)
                .frame(width: w, height: width * 1.4)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if let r = item.vodRemarks, !r.isEmpty {
                        Text(Txt.clean(r))
                            .font(.system(size: 10))
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundColor(.white)
                            .padding(3)
                    }
                }
        }
        .frame(width: stretch ? nil : width, height: width * 1.4)
    }
}

// MARK: - 首页一行推荐（行标题右侧「更多」进入栏目列表页）

struct HomeRowView: View {
    let row: HomeRow
    let onTap: (VodItem) -> Void
    var onMore: ((HomeRow) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(Txt.clean(row.title))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.primary)
                Spacer()
                if let sub = row.subTitle, !sub.isEmpty {
                    Text(Txt.clean(sub)).font(.system(size: 12)).foregroundColor(.secondary)
                }
                if let tid = row.typeId, tid > 0, let onMore {
                    Button {
                        onMore(row)
                    } label: {
                        HStack(spacing: 2) {
                            Text("更多")
                            Image(systemName: "chevron.right").font(.system(size: 10))
                        }
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                // 即时 HStack：LazyHStack 在左右滑动时会把划过的卡片剔除，
                // 表现为「只能划 5-6 个」/划回来变成空白；行内卡片数量少，直接全量渲染
                HStack(spacing: 10) {
                    ForEach(row.list ?? []) { item in
                        Button { onTap(item) } label: { VodCard(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}
