import Foundation

// MARK: - KeyMp4 流媒体本地缓存（对齐牛牛 1.7.0 KeyMp4Prepare 缓存指纹/校验思路）
// 解析接口下发 type=keymp4 的加密 mp4：下载整集 → CENC 逐样本解密 → 本地缓存播放
// - .fingerprint 记录解密密钥：密钥一变即判旧缓存失效（牛牛「资源密钥已更新，请重试」）
// - 命中缓存先做首样本 NAL 健康检查，坏文件自动清除重解密
// - 下载超时 180s、失败自动重试 2 次，避免大文件弱网一次失败就判「无法播放」
// 缓存目录 Caches/KeyMp4Cache，空间不足时由系统清理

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

    /// 已解密缓存（校验密钥指纹 + 首帧健康；不匹配自动清理）
    func cachedURL(vodId: Int, epName: String, keyHex: String) -> URL? {
        let f = cacheDir().appendingPathComponent(fileName(vodId, epName))
        guard FileManager.default.fileExists(atPath: f.path) else { return nil }
        let fp = f.deletingLastPathComponent().appendingPathComponent(f.lastPathComponent + ".fingerprint")
        if let saved = try? String(contentsOf: fp, encoding: .utf8) {
            let s = saved.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s != keyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                try? FileManager.default.removeItem(at: f)
                try? FileManager.default.removeItem(at: fp)
                return nil
            }
        }
        if !KeyMp4Decryptor.isHealthyMP4(at: f) {
            try? FileManager.default.removeItem(at: f)
            try? FileManager.default.removeItem(at: fp)
            return nil
        }
        return f
    }

    /// 准备可播放文件：命中缓存直接返回；否则下载加密 mp4 → 解密 → 落盘
    func prepare(url: URL, headers: [String: String], keyHex: String,
                 vodId: Int, epName: String,
                 onProgress: @escaping (Double) -> Void) async throws -> URL {
        let name = fileName(vodId, epName)
        let dest = cacheDir().appendingPathComponent(name)
        if let hit = cachedURL(vodId: vodId, epName: epName, keyHex: keyHex) { return hit }

        // 同一集并发去重
        if let t = inflight[name] { return try await t.value }

        let task = Task<URL, Error> {
            let dir = self.cacheDir()
            let encFile = dir.appendingPathComponent(name + ".enc")
            let fp = dir.appendingPathComponent(name + ".fingerprint")
            try? FileManager.default.removeItem(at: encFile)
            try? FileManager.default.removeItem(at: dest)
            defer { try? FileManager.default.removeItem(at: encFile) }

            // 流式下载加密 mp4（弱网/大文件失败自动重试 2 次）
            var lastErr: Error = APIError(message: "片源下载失败")
            var writtenTotal: Int64 = 0
            var expected: Int64 = -1
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? FileManager.default.removeItem(at: encFile)
                FileManager.default.createFile(atPath: encFile.path, contents: nil)
                guard let fh = FileHandle(forWritingAtPath: encFile.path) else {
                    throw APIError(message: "缓存写入失败")
                }
                var req = URLRequest(url: url)
                req.timeoutInterval = 180
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                var written: Int64 = 0
                var pending = Data()
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        try? fh.close()
                        throw APIError(message: "片源下载失败(\((resp as? HTTPURLResponse)?.statusCode ?? -1))")
                    }
                    expected = http.expectedContentLength
                    for try await b in bytes {
                        pending.append(b)
                        if pending.count >= 262144 {
                            try fh.write(contentsOf: pending)
                            written += Int64(pending.count)
                            if expected > 0 {
                                onProgress(min(Double(written) / Double(expected) * 0.5, 0.5))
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
                    lastErr = error
                    continue
                }
                if written > 0 && (expected <= 0 || written == expected) {
                    writtenTotal = written
                    lastErr = APIError(message: "片源下载为空")
                    break
                }
                lastErr = APIError(message: "片源下载不完整(\(written)/\(expected))")
            }
            guard writtenTotal > 0 else { throw lastErr }
            onProgress(0.5)

            // CENC 解密重封装（流式，对齐牛牛 ffmpeg -c copy -movflags +faststart）
            do {
                let plain = try KeyMp4Decryptor.decryptIfNeeded(
                    at: encFile, keyHex: keyHex, dest: dest,
                    onProgress: { p in onProgress(0.5 + p * 0.5) })
                try? keyHex.data(using: .utf8)?.write(to: fp)
                return plain
            } catch {
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.removeItem(at: fp)
                throw error
            }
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
