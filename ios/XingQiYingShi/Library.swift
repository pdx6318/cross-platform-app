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

    var id: String { "\(vodId)" }
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    private let key = "watchHistory"
    @Published var items: [HistoryItem] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = saved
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

    enum Kind: String, Codable { case file, hls, keymp4 }
    enum State: String, Codable { case downloading = "下载中", done = "已完成", failed = "失败" }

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
            case .downloading:
                // 上次会话的进行中任务无法跨进程恢复，标记失败可重新下载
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
               cryptKey: String? = nil) -> String? {
        let ep = Txt.clean(epName)
        let id = "\(vodId)_\(ep)"
        // 已存在：进行中/已完成不重复开；失败过的任务自动重新开始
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
        let item = DownloadItem(id: id, vodId: vodId,
                                title: Txt.clean(title),
                                epName: ep,
                                remoteURLString: url.absoluteString,
                                kind: kind,
                                headers: headers,
                                cryptKey: cryptKey)
        items.insert(item, at: 0)
        persist()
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
            return nil
        }
        switch kind {
        case .hls:
            startHLS(id: id, url: url, headers: headers)
        case .keymp4:
            startKeyMp4(id: id, url: url, headers: headers, keyHex: cryptKey ?? "")
        case .file:
            startFile(id: id, url: url, headers: headers)
        }
        return nil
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
                  url: item.remoteURL, headers: item.headers, cryptKey: item.cryptKey)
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
    }

    func fail(_ id: String) {
        update(id) { $0.state = .failed }
        fileTasks[id] = nil
        fileDelegates[id] = nil
        hlsCancelled[id] = nil
        persist()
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

    var body: some View {
        Group {
            if dm.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 40)).foregroundColor(.secondary)
                    Text("暂无下载任务").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(dm.items) { it in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(it.title).font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.primary).lineLimit(2)
                                Text(it.epName.isEmpty ? "正片" : it.epName)
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                                switch it.state {
                                case .downloading:
                                    ProgressView(value: it.progress)
                                        .progressViewStyle(.linear).tint(.red)
                                    Text(String(format: "下载中 %.0f%%", it.progress * 100))
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                case .done:
                                    Text("已完成 · 可离线播放")
                                        .font(.system(size: 11)).foregroundColor(.green)
                                case .failed:
                                    Text("下载失败")
                                        .font(.system(size: 11)).foregroundColor(.red)
                                }
                            }
                            Spacer()
                            if it.state == .done, let u = it.localURL {
                                NavigationLink {
                                    LocalPlayerView(fileURL: u, title: it.title)
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 30)).foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            if it.state == .downloading {
                                Button {
                                    dm.cancel(it)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 22)).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            if it.state == .failed {
                                Button {
                                    dm.retry(it)
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.system(size: 22)).foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("我的下载")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if dm.items.contains(where: { $0.state == .done }) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清除已完成") { dm.clearDone() }
                        .font(.system(size: 14)).foregroundColor(.red)
                }
            }
        }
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
