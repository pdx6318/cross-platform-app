import Foundation

// MARK: - KeyMp4 流媒体本地缓存
// 解析接口下发 type=keymp4 的加密 mp4：下载整集 → CENC 逐样本解密 → 本地缓存播放
// 缓存命中直接播；缓存目录 Caches/KeyMp4Cache，空间不足时由系统清理

final class StreamCache {

    static let shared = StreamCache()

    private var inflight = [String: Task<URL, Error>]()

    private init() {
        // v0.1.9: 清掉 0.1.8 及之前遗留的 keymp4 解密缓存
        // （旧版 moov 缩小后未修正 stco 偏移 → 产物按旧偏移取帧全部错位 → 黑屏只有进度条）
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KeyMp4Cache")
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func cacheDir() -> URL {
        var dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KeyMp4Cache")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var res = URLResourceValues()
        res.isExcludedFromBackup = true
        try? dir.setResourceValues(res)
        return dir
    }

    private func fileName(_ vodId: Int, _ epName: String) -> String {
        let raw = "\(vodId)_\(epName.isEmpty ? "正片" : epName)"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_- "))
        let safe = raw.components(separatedBy: allowed.inverted).joined()
            .replacingOccurrences(of: " ", with: "_")
        return (safe.isEmpty ? String(vodId) : safe) + ".mp4"
    }

    /// 已解密缓存（存在即返回，播放前可查询）
    func cachedURL(vodId: Int, epName: String) -> URL? {
        let f = cacheDir().appendingPathComponent(fileName(vodId, epName))
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// 准备可播放文件：命中缓存直接返回；否则下载加密 mp4 → 解密 → 落盘
    func prepare(url: URL, headers: [String: String], keyHex: String,
                 vodId: Int, epName: String,
                 onProgress: @escaping (Double) -> Void) async throws -> URL {
        let name = fileName(vodId, epName)
        let dest = cacheDir().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }

        // 同一集并发去重
        if let t = inflight[name] { return try await t.value }

        let task = Task<URL, Error> {
            let dir = self.cacheDir()
            let encFile = dir.appendingPathComponent(name + ".enc")
            try? FileManager.default.removeItem(at: encFile)
            try? FileManager.default.removeItem(at: dest)
            defer { try? FileManager.default.removeItem(at: encFile) }

            // 流式下载加密 mp4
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
                throw APIError(message: "缓存写入失败")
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
                            onProgress(min(Double(written) / Double(total) * 0.5, 0.5))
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
            onProgress(0.5)

            // CENC 解密重封装（流式，内存占用与文件大小无关）
            let plain = try KeyMp4Decryptor.decryptIfNeeded(at: encFile, keyHex: keyHex, dest: dest,
                                                            onProgress: { p in
                                                                onProgress(0.5 + p * 0.5)
                                                            })
            return plain
        }
        inflight[name] = task
        defer { inflight[name] = nil }
        do {
            return try await task.value
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }
}
