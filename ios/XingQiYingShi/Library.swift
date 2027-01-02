import SwiftUI
import UniformTypeIdentifiers
import Network
import AVFoundation
import AVKit
import CommonCrypto

// MARK: - 观看历史存储

struct HistoryItem: Codable, Identifiable {
    let vodId: Int
    var title: String
    var pic: String
    var lineName: String
    var epName: String
    var time: Date
    /// 续播进度（秒）：让首页「继续观看」直接跳回上次位置
    var progressSeconds: Double = 0
    var durationSeconds: Double = 0

    var id: String { "\(vodId)" }

    init(vodId: Int, title: String, pic: String, lineName: String, epName: String,
         time: Date = Date(), progressSeconds: Double = 0, durationSeconds: Double = 0) {
        self.vodId = vodId
        self.title = title
        self.pic = pic
        self.lineName = lineName
        self.epName = epName
        self.time = time
        self.progressSeconds = progressSeconds
        self.durationSeconds = durationSeconds
    }

    /// 兼容旧记录（没有进度字段时默认 0）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vodId = try c.decode(Int.self, forKey: .vodId)
        title = try c.decode(String.self, forKey: .title)
        pic = try c.decode(String.self, forKey: .pic)
        lineName = try c.decode(String.self, forKey: .lineName)
        epName = try c.decode(String.self, forKey: .epName)
        time = try c.decode(Date.self, forKey: .time)
        progressSeconds = try c.decodeIfPresent(Double.self, forKey: .progressSeconds) ?? 0
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
    }
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    private let key = "watchHistory"
    private let dismissedKey = "watchHistoryHomeDismissed"
    @Published var items: [HistoryItem] = []
    /// 首页继续观看卡上被 x 掉的影片：不再自动冒出来（不删历史记录，观看历史页仍可看）
    @Published var homeDismissed: Set<Int> = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = saved
        }
        if let d = UserDefaults.standard.array(forKey: dismissedKey) as? [Int] {
            homeDismissed = Set(d)
        }
    }

    /// 记录一次播放：同一部片只保留最新一条，置顶，上限 100 条；无痕模式下不记录
    func record(vodId: Int, title: String, pic: String?, lineName: String, epName: String) {
        if UserDefaults.standard.bool(forKey: "incognito") { return }
        let it = HistoryItem(vodId: vodId,
                             title: Txt.clean(title),
                             pic: pic ?? "",
                             lineName: Txt.clean(lineName),
                             epName: Txt.clean(epName),
                             time: Date())
        items.removeAll { $0.vodId == vodId }
        items.insert(it, at: 0)
        if items.count > 100 { items = Array(items.prefix(100)) }
        // 重新观看的片从「首页已关闭」里恢复，继续观看卡重新可见
        if homeDismissed.contains(vodId) {
            homeDismissed.remove(vodId)
            UserDefaults.standard.set(Array(homeDismissed), forKey: dismissedKey)
        }
        persist()
    }

    /// 首页继续观看候选：未点过 x 的最近 2 条（点 x 最多消 2 条就清干净，不会无限冒）
    var continueCandidates: [HistoryItem] {
        items.filter { !homeDismissed.contains($0.vodId) }.prefix(2).map { $0 }
    }

    /// 首页继续观看卡上点 x：仅从首页隐藏（不删历史），并持久化
    func dismissFromHome(vodId: Int) {
        homeDismissed.insert(vodId)
        UserDefaults.standard.set(Array(homeDismissed), forKey: dismissedKey)
        objectWillChange.send()
    }

    /// 续播进入时补回原进度，避免 record 置顶历史把进度清零
    func restoreProgress(vodId: Int, epName: String, seconds: Double) {
        guard seconds > 1 else { return }
        guard let idx = items.firstIndex(where: { $0.vodId == vodId }) else { return }
        items[idx].epName = Txt.clean(epName)
        items[idx].progressSeconds = seconds
        persist()
    }

    /// 更新当前集的播放秒数（无痕模式不记录；只有同一集才覆盖）
    func updateProgress(vodId: Int, epName: String, seconds: Double, duration: Double) {
        if UserDefaults.standard.bool(forKey: "incognito") { return }
        guard seconds > 0, duration > 0 else { return }
        let cleanEp = Txt.clean(epName)
        guard let idx = items.firstIndex(where: { $0.vodId == vodId }) else { return }
        guard items[idx].epName == cleanEp else { return }
        items[idx].progressSeconds = seconds
        items[idx].durationSeconds = duration
        persist()
    }

    /// 首页悬浮卡按 vodId 移除一条历史
    func remove(vodId: Int) {
        items.removeAll { $0.vodId == vodId }
        persist()
    }

    /// 从其它页面回到首页时刷新（其它 Tab 看的视频也能出现在继续观看卡）
    func reloadIfNeeded() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data),
           saved.count != items.count || (saved.first?.vodId != items.first?.vodId) {
            items = saved
        }
    }

    func remove(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - 网络类型检查（仅 Wi-Fi 播放/下载共用）

enum NetCheck {
    /// 当前网络是否为蜂窝（expensive）
    static func isExpensive() -> Bool {
        let monitor = NWPathMonitor()
        let sem = DispatchSemaphore(value: 0)
        var expensive = false
        monitor.pathUpdateHandler = { path in
            expensive = path.isExpensive
            sem.signal()
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        _ = sem.wait(timeout: .now() + 2)
        monitor.cancel()
        return expensive
    }
}

// MARK: - HLS(m3u8) 分段下载器
// 与安卓版下载对等：拉取 m3u8（支持 master→variant 两级）→ 逐段下载 ts 分段（支持
// AES-128 加密段解密与 fMP4 init 段）→ 顺序拼接成本地 .ts 文件，AVPlayer 可直接播放。

final class HLSDownloader {

    static func run(url: URL, headers: [String: String], dest: URL,
                    onProgress: @escaping (Double) -> Void,
                    isCancelled: @escaping () -> Bool) async -> Bool {
        do {
            let text = try await fetchPlaylistText(url, headers: headers)
            let variantURL = try await resolveVariant(url: url, text: text, headers: headers)
            let (playlistURL, playlistText) = variantURL ?? (url, text)
            return try await downloadSegments(playlistURL: playlistURL,
                                              text: playlistText,
                                              headers: headers,
                                              dest: dest,
                                              onProgress: onProgress,
                                              isCancelled: isCancelled)
        } catch {
            return false
        }
    }

    private static func request(_ url: URL, headers: [String: String]) -> URLRequest {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    private static func fetchPlaylistText(_ url: URL, headers: [String: String]) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(for: request(url, headers: headers))
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        guard let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw URLError(.cannotDecodeContentData)
        }
        return s
    }

    /// master playlist 时下钻到第一个 variant（最高带宽优先）
    private static func resolveVariant(url: URL, text: String, headers: [String: String]) async throws -> (URL, String)? {
        guard text.contains("#EXT-X-STREAM-INF") else { return nil }
        let lines = text.components(separatedBy: .newlines)
        var best: (bandwidth: Int, uri: String)? = nil
        var i = 0
        while i < lines.count {
            let l = lines[i].trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("#EXT-X-STREAM-INF") {
                var j = i + 1
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty
                        || lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("#") { j += 1 }
                if j < lines.count {
                    let bw = Int(bwValue(l, "BANDWIDTH")) ?? 0
                    if best == nil || bw > best!.bandwidth {
                        best = (bw, lines[j].trimmingCharacters(in: .whitespaces))
                    }
                }
            }
            i += 1
        }
        guard let chosen = best else { return nil }
        let vURL = resolveURL(base: url, ref: chosen.uri)
        let t = try await fetchPlaylistText(vURL, headers: headers)
        return (vURL, t)
    }

    private static func bwValue(_ line: String, _ key: String) -> String {
        for attr in line.replacingOccurrences(of: "#EXT-X-STREAM-INF:", with: "").split(separator: ",") {
            let kv = attr.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces).uppercased() == key {
                return String(kv[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        return ""
    }

    private static func resolveURL(base: URL, ref: String) -> URL {
        if let u = URL(string: ref), u.scheme != nil { return u }
        return URL(string: ref, relativeTo: base) ?? base
    }

    private static func downloadSegments(playlistURL: URL, text: String, headers: [String: String],
                                         dest: URL,
                                         onProgress: @escaping (Double) -> Void,
                                         isCancelled: @escaping () -> Bool) async throws -> Bool {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 解析加密 key 与 fMP4 init 段
        var keyURL: URL? = nil
        var keyIV: Data? = nil
        var initSegURL: URL? = nil
        for l in lines {
            if l.hasPrefix("#EXT-X-KEY") {
                let uri = attrValue(l, "URI")
                if !uri.isEmpty { keyURL = resolveURL(base: playlistURL, ref: uri) }
                if let ivHex = ivValue(l) { keyIV = Data(hexString: ivHex) }
            } else if l.hasPrefix("#EXT-X-MAP") {
                let uri = attrValue(l, "URI")
                if !uri.isEmpty { initSegURL = resolveURL(base: playlistURL, ref: uri) }
            }
        }
        var keyData: Data? = nil
        if let ku = keyURL {
            let (d, resp) = try await URLSession.shared.data(for: request(ku, headers: headers))
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), d.count == 16 {
                keyData = d
            }
        }

        let segRefs = lines.filter { !$0.hasPrefix("#") }
        let total = segRefs.count
        guard total > 0 else { throw URLError(.badServerResponse) }

        // 建文件
        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        guard let fh = FileHandle(forWritingAtPath: dest.path) else { throw URLError(.cannotCreateFile) }
        defer { try? fh.close() }

        // fMP4 init 段
        if let iu = initSegURL {
            let (d, resp) = try await URLSession.shared.data(for: request(iu, headers: headers))
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                try fh.write(contentsOf: d)
            }
        }

        for (idx, ref) in segRefs.enumerated() {
            if isCancelled() { return false }
            let su = resolveURL(base: playlistURL, ref: ref)
            // 单段失败重试（站点 CDN 偶发 403/超时，整单放弃代价过高）
            var data: Data? = nil
            for attempt in 0..<3 {
                do {
                    let (d, resp) = try await URLSession.shared.data(for: request(su, headers: headers))
                    if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), !d.isEmpty {
                        data = d
                        break
                    }
                } catch { }
                if attempt == 2 { throw URLError(.badServerResponse) }
                if isCancelled() { return false }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard let segData = data else { throw URLError(.badServerResponse) }
            var payload = segData
            if let k = keyData {
                let iv = keyIV ?? Data(hexString: String(format: "%032X", idx)) // 无 IV 时用媒体序号
                if let dec = aesDecrypt(segData, key: k, iv: iv) { payload = dec }
            }
            try fh.write(contentsOf: payload)
            onProgress(Double(idx + 1) / Double(total))
        }
        return true
    }

    private static func attrValue(_ line: String, _ key: String) -> String {
        let parts = line.split(separator: ":", maxSplits: 1)
        let body = parts.count > 1 ? String(parts[1]) : ""
        for attr in body.split(separator: ",") {
            let kv = attr.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces).uppercased() == key {
                return String(kv[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return ""
    }

    private static func ivValue(_ line: String) -> String? {
        let body = line.split(separator: ":", maxSplits: 1).count > 1
            ? line.split(separator: ":", maxSplits: 1)[1] : ""
        for attr in body.split(separator: ",") {
            let kv = attr.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0].trimmingCharacters(in: .whitespaces).uppercased() == "IV" {
                return String(kv[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\" 0x"))
            }
        }
        return nil
    }

    /// AES-128-CBC PKCS7 解密（HLS 标准 EXT-X-KEY）
    private static func aesDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard key.count == kCCKeySizeAES128, iv.count == kCCBlockSizeAES128, data.count > 0 else { return nil }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCount = out.count
        var outLen = 0
        let status = out.withUnsafeMutableBytes { ob -> CCCryptorStatus in
            data.withUnsafeBytes { db -> CCCryptorStatus in
                key.withUnsafeBytes { kb -> CCCryptorStatus in
                    iv.withUnsafeBytes { ib -> CCCryptorStatus in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES128),
                                CCOptions(kCCOptionPKCS7Padding),
                                kb.baseAddress, key.count, ib.baseAddress,
                                db.baseAddress, data.count,
                                ob.baseAddress, outCount, &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess, outLen > 0 else { return nil }
        return out.prefix(outLen)
    }
}

extension Data {
    init(hexString: String) {
        var d = Data()
        var hex = hexString.trimmingCharacters(in: .whitespaces)
        if hex.count % 2 == 1 { hex = "0" + hex }
        var idx = hex.startIndex
        while idx < hex.endIndex, let hi = hex[idx].hexDigitValue,
              let nx = hex.index(idx, offsetBy: 1, limitedBy: hex.endIndex),
              let lo = hex[nx].hexDigitValue {
            d.append(UInt8(hi << 4 | lo))
            idx = hex.index(after: nx)
        }
        self = d
    }
}

// MARK: - 下载管理

struct DownloadItem: Codable, Identifiable {
    let id: String           // vodId + epName 唯一
    let vodId: Int
    var title: String
    var epName: String
    var remoteURLString: String
    var kind: Kind = .file
    var headers: [String: String] = [:]
    var cryptKey: String? = nil   // keymp4 加密流的解密密钥（hex）
    var progress: Double = 0
    var state: State = .downloading
    var localPath: String?
    var typeId: Int? = nil        // 所属栏目 id（用于「我的下载」按栏目分类）
    var pic: String? = nil        // 剧集封面（用于「我的下载」图文卡片）

    enum Kind: String, Codable { case file, hls, keymp4 }
    enum State: String, Codable {
        case waiting = "排队中"
        case downloading = "下载中"
        case done = "已完成"
        case failed = "失败"
    }

    enum CodingKeys: String, CodingKey {
        case id, vodId, title, epName, remoteURLString, kind, headers, cryptKey
        case progress, state, localPath, typeId, pic
    }

    /// 兼容旧版本持久化的下载记录（新增 typeId/pic/waiting 字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        vodId = try c.decode(Int.self, forKey: .vodId)
        title = try c.decode(String.self, forKey: .title)
        epName = try c.decode(String.self, forKey: .epName)
        remoteURLString = try c.decode(String.self, forKey: .remoteURLString)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .file
        headers = (try? c.decode([String: String].self, forKey: .headers)) ?? [:]
        cryptKey = try? c.decode(String.self, forKey: .cryptKey)
        progress = (try? c.decode(Double.self, forKey: .progress)) ?? 0
        state = (try? c.decode(State.self, forKey: .state)) ?? .failed
        localPath = try? c.decode(String.self, forKey: .localPath)
        typeId = try? c.decode(Int.self, forKey: .typeId)
        pic = try? c.decode(String.self, forKey: .pic)
    }

    init(id: String, vodId: Int, title: String, epName: String, remoteURLString: String,
         kind: Kind = .file, headers: [String: String] = [:], cryptKey: String? = nil,
         progress: Double = 0, state: State = .downloading, localPath: String? = nil,
         typeId: Int? = nil, pic: String? = nil) {
        self.id = id
        self.vodId = vodId
        self.title = title
        self.epName = epName
        self.remoteURLString = remoteURLString
        self.kind = kind
        self.headers = headers
        self.cryptKey = cryptKey
        self.progress = progress
        self.state = state
        self.localPath = localPath
        self.typeId = typeId
        self.pic = pic
    }

    var remoteURL: URL { URL(string: remoteURLString) ?? URL(fileURLWithPath: "/dev/null") }
    var localURL: URL? {
        guard let p = localPath else { return nil }
        return URL(fileURLWithPath: p)
    }
}

final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    @Published var items: [DownloadItem] = []

    private let persistKey = "downloadItems"
    private var fileTasks: [String: URLSessionDownloadTask] = [:]
    private var fileDelegates: [String: FileDelegate] = [:]
    private var hlsCancelled: [String: Bool] = [:]
    /// 同时最多 3 个活跃下载，避免「全部下载」一次拉几十集打满带宽/内存
    private let maxConcurrent = 3

    init() {
        restore()
    }

    // MARK: 持久化（结构变化时写盘；进度刷新不写，避免高频 IO）

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: persistKey),
              let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        let fm = FileManager.default
        items = saved.map { it in
            var x = it
            switch x.state {
            case .done:
                if let p = x.localPath, fm.fileExists(atPath: p) {
                    // v0.1.9: 旧版 keymp4 解密产物 stco 偏移错位（播放黑屏）→ 校验不通过则作废重下
                    if x.kind == .keymp4, !KeyMp4Decryptor.isHealthyMP4(at: URL(fileURLWithPath: p)) {
                        try? fm.removeItem(atPath: p)
                        x.state = .failed
                        x.localPath = nil
                    } else {
                        x.progress = 1
                    }
                } else {
                    x.state = .failed
                    x.localPath = nil
                }
            case .downloading, .waiting:
                // 上次会话的进行中/排队任务无法跨进程恢复，标记失败可重新下载
                x.state = .failed
            default:
                break
            }
            return x
        }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: persistKey)
        }
    }

    private func update(_ id: String, _ mutate: (inout DownloadItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            mutate(&items[i])
        }
    }

    // MARK: 发起下载

    /// 发起下载。返回 nil=已开始；返回文案=拒绝原因（仅 Wi-Fi 限制等）
    @discardableResult
    func start(vodId: Int, title: String, epName: String, url: URL, headers: [String: String] = [:],
               cryptKey: String? = nil, typeId: Int? = nil, pic: String? = nil) -> String? {
        let ep = Txt.clean(epName)
        let id = "\(vodId)_\(ep)"
        // 已存在：进行中/排队/已完成不重复开；失败过的任务自动重新开始
        if let idx = items.firstIndex(where: { $0.id == id }) {
            if items[idx].state == .failed {
                items.remove(at: idx)
                persist()
            } else {
                return nil
            }
        }
        // 仅允许 Wi-Fi 下载（仅限制开启后新建的任务，已有任务不受影响）
        if UserDefaults.standard.object(forKey: "wifiOnlyDownload") == nil
            || UserDefaults.standard.bool(forKey: "wifiOnlyDownload") {
            if NetCheck.isExpensive() {
                return "当前为蜂窝网络，已开启「仅允许 Wi-Fi 下载」（可在 设置-播放下载 关闭）"
            }
        }
        let kind: DownloadItem.Kind = cryptKey != nil ? .keymp4 : (isHLS(url) ? .hls : .file)
        let active = items.filter { $0.state == .downloading || $0.state == .waiting }.count
        let item = DownloadItem(id: id, vodId: vodId,
                                title: Txt.clean(title),
                                epName: ep,
                                remoteURLString: url.absoluteString,
                                kind: kind,
                                headers: headers,
                                cryptKey: cryptKey,
                                state: active < maxConcurrent ? .downloading : .waiting,
                                typeId: typeId,
                                pic: pic)
        items.insert(item, at: 0)
        persist()
        if item.state == .downloading {
            launch(item)
        }
        return nil
    }

    /// 按并发上限启动一个已入队的任务
    private func launch(_ item: DownloadItem) {
        let id = item.id
        let url = item.remoteURL
        let headers = item.headers
        // 本地文件（如已解密缓存）直接复制入库，不再走网络下载
        if url.isFileURL {
            let dest = downloadDir().appendingPathComponent(safeName(id) + ".mp4")
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.copyItem(at: url, to: dest)
                markDone(id: id, location: dest)
            } catch {
                fail(id)
            }
            return
        }
        switch item.kind {
        case .hls:
            startHLS(id: id, url: url, headers: headers)
        case .keymp4:
            startKeyMp4(id: id, url: url, headers: headers, keyHex: item.cryptKey ?? "")
        case .file:
            startFile(id: id, url: url, headers: headers)
        }
    }

    /// 有任务结束/失败/取消时补位启动排队任务
    private func pump() {
        var slots = maxConcurrent - items.filter { $0.state == .downloading }.count
        guard slots > 0 else { return }
        // 按加入顺序（items 是倒序插入）取最早排队的任务
        for item in items.reversed() where item.state == .waiting {
            update(item.id) { $0.state = .downloading }
            launch(item)
            slots -= 1
            if slots <= 0 { break }
        }
        persist()
    }

    private func isHLS(_ url: URL) -> Bool {
        url.pathExtension.lowercased().contains("m3u8")
            || url.absoluteString.contains(".m3u8")
    }

    /// 重新下载失败的任务
    func retry(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        persist()
        _ = start(vodId: item.vodId, title: item.title, epName: item.epName,
                  url: item.remoteURL, headers: item.headers, cryptKey: item.cryptKey,
                  typeId: item.typeId, pic: item.pic)
    }

    /// 整部剧重试所有失败任务
    func retryFailed(vodId: Int) {
        let failed = items.filter { $0.vodId == vodId && $0.state == .failed }
        for it in failed { retry(it) }
    }

    /// 删除整部剧的所有下载任务（含本地文件）
    func removeGroup(vodId: Int) {
        for it in items where it.vodId == vodId {
            cancel(it)
        }
    }

    /// 删除单个已完成/失败任务（含本地文件）
    func remove(_ item: DownloadItem) {
        cancel(item)
    }

    private func startFile(id: String, url: URL, headers: [String: String]) {
        let del = FileDelegate(id: id, manager: self)
        fileDelegates[id] = del
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let task = fileSession.downloadTask(with: req)
        task.delegate = del
        fileTasks[id] = task
        task.resume()
    }

    private lazy var fileSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)
    }()

    private func startHLS(id: String, url: URL, headers: [String: String]) {
        hlsCancelled[id] = false
        let dest = downloadDir().appendingPathComponent(safeName(id) + ".ts")
        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            let ok = await HLSDownloader.run(url: url, headers: headers, dest: dest,
                                             onProgress: { p in
                                                 DispatchQueue.main.async {
                                                     self.update(id) { $0.progress = p }
                                                 }
                                             },
                                             isCancelled: { self.hlsCancelled[id] == true })
            DispatchQueue.main.async {
                if ok {
                    self.markDone(id: id, location: dest)
                } else if self.hlsCancelled[id] != true {
                    self.fail(id)
                }
            }
        }
    }

    /// keymp4 加密 mp4 下载：整集下载 → CENC 逐样本解密 → 明文 mp4 落盘
    private func startKeyMp4(id: String, url: URL, headers: [String: String], keyHex: String) {
        let dest = downloadDir().appendingPathComponent(safeName(id) + ".mp4")
        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            var ok = false
            do {
                // 下载加密文件到临时 .enc
                let encFile = self.downloadDir().appendingPathComponent(safeName(id) + ".enc")
                try? FileManager.default.removeItem(at: encFile)
                defer { try? FileManager.default.removeItem(at: encFile) }

                var req = URLRequest(url: url)
                req.timeoutInterval = 60
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw APIError(message: "片源下载失败(\((resp as? HTTPURLResponse)?.statusCode ?? -1))")
                }
                let total = http.expectedContentLength
                FileManager.default.createFile(atPath: encFile.path, contents: nil)
                guard let fh = FileHandle(forWritingAtPath: encFile.path) else {
                    throw APIError(message: "下载文件创建失败")
                }
                var written: Int64 = 0
                var pending = Data()
                do {
                    for try await b in bytes {
                        pending.append(b)
                        if pending.count >= 262144 {
                            try fh.write(contentsOf: pending)
                            written += Int64(pending.count)
                            if total > 0 {
                                let p = min(Double(written) / Double(total) * 0.9, 0.9)
                                DispatchQueue.main.async { self.update(id) { $0.progress = p } }
                            }
                            pending.removeAll(keepingCapacity: true)
                        }
                    }
                    if !pending.isEmpty {
                        try fh.write(contentsOf: pending)
                        written += Int64(pending.count)
                    }
                    try? fh.close()
                } catch {
                    try? fh.close()
                    throw error
                }
                guard written > 0 else { throw APIError(message: "片源下载为空") }
                if total > 0 {
                    DispatchQueue.main.async { self.update(id) { $0.progress = 0.9 } }
                }
                // 解密（流式，失败会抛错而不会越界崩溃）
                _ = try KeyMp4Decryptor.decryptIfNeeded(at: encFile, keyHex: keyHex, dest: dest,
                                                        onProgress: { p in
                                                            DispatchQueue.main.async {
                                                                self.update(id) { $0.progress = 0.9 + p * 0.1 }
                                                            }
                                                        })
                ok = FileManager.default.fileExists(atPath: dest.path)
            } catch {
                ok = false
                try? FileManager.default.removeItem(at: dest)
            }
            DispatchQueue.main.async {
                if ok {
                    self.markDone(id: id, location: dest)
                } else {
                    self.fail(id)
                }
            }
        }
    }

    // MARK: 状态推进

    func markDone(id: String, location: URL) {
        update(id) {
            $0.state = .done
            $0.progress = 1
            $0.localPath = location.path
        }
        fileTasks[id] = nil
        fileDelegates[id] = nil
        hlsCancelled[id] = nil
        persist()
        pump()
    }

    func fail(_ id: String) {
        update(id) { $0.state = .failed }
        fileTasks[id] = nil
        fileDelegates[id] = nil
        hlsCancelled[id] = nil
        persist()
        pump()
    }

    /// 取消（被用户主动取消）：停止任务并清理已落盘的半成品
    func cancel(_ item: DownloadItem) {
        if item.kind == .hls {
            hlsCancelled[item.id] = true
        } else {
            fileTasks[item.id]?.cancel()
            fileTasks[item.id] = nil
            fileDelegates[item.id] = nil
        }
        if let p = item.localPath {
            try? FileManager.default.removeItem(atPath: p)
        }
        items.removeAll { $0.id == item.id }
        persist()
        pump()
    }

    func clearDone() {
        for it in items where it.state == .done {
            if let p = it.localPath {
                try? FileManager.default.removeItem(atPath: p)
            }
        }
        items.removeAll { $0.state == .done }
        persist()
    }

    func downloadDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func safeName(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "&", with: "_")
    }

    // MARK: - 直链下载代理（mp4 等单文件）

    final class FileDelegate: NSObject, URLSessionDownloadDelegate {
        let id: String
        let manager: DownloadManager
        init(id: String, manager: DownloadManager) { self.id = id; self.manager = manager }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let dir = manager.downloadDir()
            let dest = dir.appendingPathComponent(manager.safeName(id) + ".mp4")
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: location, to: dest)
                DispatchQueue.main.async { self.manager.markDone(id: self.id, location: dest) }
            } catch {
                DispatchQueue.main.async { self.manager.fail(self.id) }
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            DispatchQueue.main.async {
                self.manager.update(self.id) { $0.progress = p }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let e = error else { return }
            if (e as NSError).code == NSURLErrorCancelled { return }
            DispatchQueue.main.async { self.manager.fail(self.id) }
        }
    }
}

// MARK: - 观看历史页

struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 40)).foregroundColor(.secondary)
                    Text("还没有观看记录").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.items) { h in
                        NavigationLink {
                            DetailView(vodId: h.vodId, title: h.title)
                        } label: {
                            HStack(spacing: 12) {
                                PosterImage(urlString: h.pic, placeholderText: h.title)
                                    .frame(width: 72, height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(h.title).font(.system(size: 15, weight: .medium))
                                        .foregroundColor(.primary).lineLimit(2)
                                    if !h.lineName.isEmpty || !h.epName.isEmpty {
                                        Text([h.lineName, h.epName].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.system(size: 12)).foregroundColor(.red).lineLimit(1)
                                    }
                                    Text(h.time.formatted(.dateTime.month().day().hour().minute()))
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { store.remove(at: $0) }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("观看历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.items.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { store.clear() }
                        .font(.system(size: 14)).foregroundColor(.red)
                }
            }
        }
    }
}

// MARK: - 下载管理页

struct DownloadView: View {
    @ObservedObject private var dm = DownloadManager.shared

    /// 0 = 按剧名分组；1 = 按栏目分类（栏目下仍按剧名分组）
    @State private var mode = 0
    @State private var keyword = ""
    @State private var showSearch = false
    @State private var selectedCategory: Int? = nil
    @State private var collapsed: Set<Int> = []

    private struct SeriesGroup {
        let vodId: Int
        let title: String
        let typeId: Int?
        let pic: String?
        var items: [DownloadItem]
    }

    private struct CategoryGroup: Identifiable {
        let id: Int
        let name: String
    }

    /// 搜索过滤（剧名 / 集名 / 栏目名）
    private var filtered: [DownloadItem] {
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return dm.items.filter { it in
            if mode == 1, let c = selectedCategory, it.typeId != c { return false }
            if !k.isEmpty {
                return it.title.lowercased().contains(k)
                    || it.epName.lowercased().contains(k)
                    || CategoryNames.name(for: it.typeId).lowercased().contains(k)
            }
            return true
        }
    }

    /// 按剧名分组：保持最新任务的剧在前
    private var groups: [SeriesGroup] {
        var map: [Int: SeriesGroup] = [:]
        var order: [Int] = []
        for it in filtered {
            if map[it.vodId] == nil {
                let pic = it.pic ?? dm.items.first(where: { $0.vodId == it.vodId })?.pic
                map[it.vodId] = SeriesGroup(vodId: it.vodId, title: it.title,
                                            typeId: it.typeId, pic: pic, items: [])
                order.append(it.vodId)
            }
            map[it.vodId]?.items.append(it)
        }
        return order.compactMap { map[$0] }
    }

    /// 当前下载里出现过的栏目（按剧分组顺序）
    private var categories: [CategoryGroup] {
        var seen = Set<Int>()
        var out: [CategoryGroup] = []
        for g in groups {
            if let tid = g.typeId, !seen.contains(tid) {
                seen.insert(tid)
                out.append(CategoryGroup(id: tid, name: CategoryNames.name(for: tid)))
            }
        }
        return out
    }

    private var doneCount: Int { dm.items.filter { $0.state == .done }.count }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部：按剧名 / 按栏目 切换 + 搜索 + 清除已完成
            HStack(spacing: 8) {
                Picker("", selection: $mode) {
                    Text("按剧名").tag(0)
                    Text("按栏目").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity)

                Button {
                    withAnimation { showSearch.toggle() }
                    if !showSearch { keyword = "" }
                } label: {
                    Image(systemName: showSearch ? "xmark" : "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.primary)
                        .frame(width: 32, height: 32)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)

                if doneCount > 0 {
                    Button("清除已完成") { dm.clearDone() }
                        .font(.system(size: 12)).foregroundColor(.red)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            if showSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundColor(.secondary)
                    TextField("搜索已下载视频", text: $keyword)
                        .font(.system(size: 14))
                    if !keyword.isEmpty {
                        Button { keyword = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
            }

            if mode == 1 && !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        catChip(id: nil, name: "全部")
                        ForEach(categories, id: \.id) { c in
                            catChip(id: c.id, name: c.name)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }
            }

            // 内容区
            Group {
                if dm.items.isEmpty {
                    emptyState(icon: "arrow.down.circle", text: "暂无下载任务",
                               sub: "在影片详情页点「下载全部」或选集下载")
                } else if groups.isEmpty {
                    emptyState(icon: "magnifyingglass", text: "未找到相关下载",
                               sub: "换个关键词或栏目再试试")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if mode == 1, selectedCategory == nil {
                                // 按栏目展示：每个栏目一个小标题 + 剧名分组
                                ForEach(categories, id: \.id) { c in
                                    let catGroups = groups.filter { $0.typeId == c.id }
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack(spacing: 6) {
                                            Rectangle().fill(Color.red).frame(width: 3, height: 15)
                                            Text(c.name).font(.system(size: 14, weight: .bold))
                                            Text("\(catGroups.count) 部")
                                                .font(.system(size: 11)).foregroundColor(.secondary)
                                            Spacer()
                                        }
                                        ForEach(catGroups, id: \.vodId) { g in
                                            groupCard(g)
                                        }
                                    }
                                }
                            } else {
                                ForEach(groups, id: \.vodId) { g in
                                    groupCard(g)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("我的下载")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func catChip(id: Int?, name: String) -> some View {
        let active = selectedCategory == id
        return Button {
            selectedCategory = id
        } label: {
            Text(name)
                .font(.system(size: 13, weight: active ? .bold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(active ? Color.red : Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 14))
                .foregroundColor(active ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func emptyState(icon: String, text: String, sub: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40)).foregroundColor(.secondary)
            Text(text).font(.system(size: 15)).foregroundColor(.secondary)
            Text(sub).font(.system(size: 12)).foregroundColor(.secondary.opacity(0.8))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 剧名分组卡片：封面 + 剧名 + 栏目 + 集数进度 + 展开集数列表 + 整剧操作
    private func groupCard(_ g: SeriesGroup) -> some View {
        let isCollapsed = collapsed.contains(g.vodId)
        let done = g.items.filter { $0.state == .done }.count
        let actives = g.items.filter { $0.state == .downloading }
        let waiting = g.items.filter { $0.state == .waiting }.count
        let failed = g.items.filter { $0.state == .failed }.count
        let avg = actives.isEmpty ? 0 : actives.reduce(0) { $0 + $1.progress } / Double(actives.count)
        let sorted = g.items.sorted { epSortKey($0.epName) < epSortKey($1.epName) }

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isCollapsed { collapsed.remove(g.vodId) } else { collapsed.insert(g.vodId) }
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    PosterImage(urlString: g.pic, placeholderText: g.title)
                        .frame(width: 46, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(g.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.primary).lineLimit(1)
                        HStack(spacing: 5) {
                            Text(CategoryNames.name(for: g.typeId))
                                .font(.system(size: 11)).foregroundColor(.red)
                            Text("·")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                            Text("已下载 \(done)/\(g.items.count) 集")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                            if failed > 0 {
                                Text("· \(failed) 集失败").font(.system(size: 11)).foregroundColor(.orange)
                            }
                        }
                        if !actives.isEmpty || waiting > 0 {
                            ProgressView(value: avg)
                                .progressViewStyle(.linear).tint(.red)
                            Text(actives.isEmpty ? "排队中 \(waiting) 集"
                                 : "下载中 \(actives.count) 集\(waiting > 0 ? " · 排队 \(waiting) 集" : "")")
                                .font(.system(size: 10)).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                Divider().padding(.leading, 10)
                ForEach(sorted, id: \.id) { it in
                    episodeRow(it)
                    Divider().padding(.leading, 56)
                }
                HStack(spacing: 14) {
                    NavigationLink {
                        DetailView(vodId: g.vodId, title: g.title)
                    } label: {
                        Label("查看影片", systemImage: "film")
                            .font(.system(size: 12)).foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                    if failed > 0 {
                        Button {
                            dm.retryFailed(vodId: g.vodId)
                        } label: {
                            Label("重试失败", systemImage: "arrow.clockwise")
                                .font(.system(size: 12)).foregroundColor(.orange)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button {
                        dm.removeGroup(vodId: g.vodId)
                    } label: {
                        Label("删除本剧", systemImage: "trash")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func episodeRow(_ it: DownloadItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(it.epName.isEmpty ? "正片" : it.epName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary).lineLimit(1)
                switch it.state {
                case .waiting:
                    Text("排队中，等待空闲带宽").font(.system(size: 11)).foregroundColor(.secondary)
                case .downloading:
                    ProgressView(value: it.progress)
                        .progressViewStyle(.linear).tint(.red)
                    Text(String(format: "下载中 %.0f%%", it.progress * 100))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                case .done:
                    Text("已完成 · 可离线播放").font(.system(size: 11)).foregroundColor(.green)
                case .failed:
                    Text("下载失败，点右侧重试").font(.system(size: 11)).foregroundColor(.red)
                }
            }
            Spacer()
            if it.state == .done, let u = it.localURL {
                NavigationLink {
                    LocalPlayerView(fileURL: u, title: "\(it.title) · \(it.epName)")
                } label: {
                    Image(systemName: "play.circle.fill").font(.system(size: 26)).foregroundColor(.red)
                }
                .buttonStyle(.plain)
                Button { dm.remove(it) } label: {
                    Image(systemName: "trash").font(.system(size: 14)).foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            } else if it.state == .downloading || it.state == .waiting {
                Button { dm.cancel(it) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                Button { dm.retry(it) } label: {
                    Image(systemName: "arrow.clockwise.circle.fill").font(.system(size: 22)).foregroundColor(.red)
                }
                .buttonStyle(.plain)
                Button { dm.remove(it) } label: {
                    Image(systemName: "trash").font(.system(size: 14)).foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    /// 集名自然排序：「第2集」排在「第10集」前
    private func epSortKey(_ s: String) -> (Int, String) {
        let nums = s.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        let n = Int(nums.first ?? "") ?? Int.max
        return (n, s)
    }
}

// MARK: - 本地文件播放器（离线已下载视频：mp4 / 拼接 ts 均支持）

struct LocalPlayerView: View {
    let fileURL: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            PlayerView(url: fileURL)
                .ignoresSafeArea()
            HStack(spacing: 6) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                Text(title).font(.system(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .background(LinearGradient(colors: [.black.opacity(0.55), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea(edges: .top))
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // 关闭本地播放器兜底暂停
        .onDisappear { PlayerRegistry.shared.pauseAll() }
    }
}

// MARK: - 本地收藏（图3「我的收藏」入口；无痕模式下同样不记录）

struct FavoriteItem: Codable, Identifiable {
    let vodId: Int
    var title: String
    var pic: String
    var remarks: String
    var time: Date

    var id: Int { vodId }
}

final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()
    private let key = "favorites"
    @Published var items: [FavoriteItem] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([FavoriteItem].self, from: data) {
            items = saved
        }
    }

    func isFavorite(_ vodId: Int) -> Bool {
        items.contains { $0.vodId == vodId }
    }

    func toggle(vodId: Int, title: String, pic: String?, remarks: String?) -> Bool {
        if items.contains(where: { $0.vodId == vodId }) {
            items.removeAll { $0.vodId == vodId }
            UserDefaults.standard.set(false, forKey: "fav_\(vodId)")
            persist()
            return false
        }
        if UserDefaults.standard.bool(forKey: "incognito") { return false }
        items.insert(FavoriteItem(vodId: vodId,
                                  title: Txt.clean(title),
                                  pic: pic ?? "",
                                  remarks: Txt.clean(remarks ?? ""),
                                  time: Date()), at: 0)
        UserDefaults.standard.set(true, forKey: "fav_\(vodId)")
        persist()
        return true
    }

    func remove(at offsets: IndexSet) {
        let ids = offsets.map { items[$0].vodId }
        items.remove(atOffsets: offsets)
        ids.forEach { UserDefaults.standard.set(false, forKey: "fav_\($0)") }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// 我的收藏页：网格展示本地收藏
struct FavoritesView: View {
    @StateObject private var store = FavoritesStore.shared

    var body: some View {
        Group {
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "star")
                        .font(.system(size: 40)).foregroundColor(.secondary)
                    Text("还没有收藏的影片")
                        .font(.system(size: 14)).foregroundColor(.secondary)
                    Text("在详情页点右上角 ☆ 收藏")
                        .font(.system(size: 12)).foregroundColor(.secondary.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    let cols = [GridItem(.adaptive(minimum: 105), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(store.items) { f in
                            NavigationLink {
                                DetailView(vodId: f.vodId, title: f.title)
                            } label: {
                                VodCard(item: VodItem(vodId: f.vodId,
                                                      vodName: f.title,
                                                      vodPic: f.pic,
                                                      vodRemarks: f.remarks),
                                        width: 105)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
        .navigationTitle("我的收藏")
        .navigationBarTitleDisplayMode(.inline)
    }
}
