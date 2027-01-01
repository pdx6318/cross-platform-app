import Foundation
import CommonCrypto

// MARK: - KeyMp4 (CENC) 解密器 v2
// 「星期短剧」等线路解析接口下发 type=keymp4 的加密 mp4（字节系 CDN tos-cn-v）：
// - 容器为普通 mp4（ftyp/moov/mdat），moov 结构完整 → 时长/进度条正常
// - 但视频/音频样本（mdat）按 CENC 逐样本 AES-128-CTR 加密 → AVPlayer 解不出画面（黑屏但时间轴在走）
// 加密形态（与 FFmpeg mov demuxer 的 -decryption_key 行为等价）：
// - stsd entry 为 encv/enca，内含 sinf(schm=cenc)/schi/tenc
// - stbl 含 senc（每样本 IV，长度看 tenc 的 default_Per_Sample_IV_Size，常见 8，也支持 16/常量 IV）
// - 每样本：AES-128-CTR，IV16 = senc IV（不足补 0）+ 计数，样本间独立
// 解密后重封装：mdat 样本数据原地替换为明文；stsd entry 按 sinf>frma 还原为原格式
// （hvc1/hev1/avc1/mp4a）并剥除 sinf；stbl 剥除 senc/saio/saiz/sgpd/sbgp。产物 AVPlayer 可直接播放。
//
// v2 关键修复（v0.1.8）：
// 1) 全程 FileHandle 流式读写：内存占用与文件大小无关，不再整集读入内存再拷贝一份（老机型不再闪退）
// 2) 所有 box/样本表/IV 读取全部做越界保护：结构异常抛明确错误，不再数组越界崩溃
// 3) senc 按 tenc 声明的 IV 长度解析（修 16 字节 IV 流把 IV 后半段误当 subsample 计数导致越界闪退）
// 4) AES-CTR 显式传 kCCModeOptionCTR_BE：与 FFmpeg av_aes_ctr 的大端计数器一致

enum KeyMp4Decryptor {

    static func decryptIfNeeded(at src: URL, keyHex: String, dest: URL,
                                onProgress: @escaping (Double) -> Void) throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        guard let key = keyFromHex(keyHex) else { throw APIError(message: "解密密钥无效") }
        guard let attrs = try? fm.attributesOfItem(atPath: src.path),
              let num = attrs[.size] as? NSNumber, num.int64Value > 64 else {
            throw APIError(message: "缓存文件损坏")
        }
        let fileSize = num.int64Value

        let reader: FileHandle
        do { reader = try FileHandle(forReadingFrom: src) } catch {
            throw APIError(message: "缓存文件无法打开")
        }
        var readerClosed = false
        func closeReader() {
            if !readerClosed { readerClosed = true; try? reader.close() }
        }
        defer { closeReader() }

        // 1. 顶层 box 扫描（只读 16 字节头，不载入整文件）
        var top: [TopBox] = []
        var off: Int64 = 0
        while off + 8 <= fileSize {
            try? reader.seek(toOffset: UInt64(off))
            guard let hdr = try? reader.read(upToCount: 16),
                  hdr.count >= 8, let s32 = hdr.rdU32(0) else { break }
            var boxSize = Int64(s32)
            let type = String(bytes: hdr[4..<8], encoding: .ascii) ?? "????"
            var headerSize: Int64 = 8
            if boxSize == 1 {
                guard hdr.count >= 16, let big = hdr.rdU64(8), big <= UInt64(Int64.max) else { break }
                boxSize = Int64(big)
                headerSize = 16
            } else if boxSize == 0 {
                boxSize = fileSize - off
            }
            guard boxSize >= headerSize, off + boxSize <= fileSize else { break }
            top.append(TopBox(type: type, offset: off, size: boxSize, headerSize: headerSize))
            off += boxSize
        }

        // 无 moov / moov 异常大 → 视为未加密，直接拷贝
        guard let moovTop = top.first(where: { $0.type == "moov" }),
              moovTop.size <= 256 * 1024 * 1024 else {
            closeReader()
            try copyFile(src, dest)
            return dest
        }

        // 2. 只读 moov（通常几百 KB）
        let moovLen = Int(moovTop.size - moovTop.headerSize)
        do {
            try reader.seek(toOffset: UInt64(moovTop.offset + moovTop.headerSize))
        } catch { throw APIError(message: "缓存文件读取失败") }
        guard let moovData = try? reader.read(upToCount: moovLen), moovData.count == moovLen else {
            throw APIError(message: "缓存文件读取失败")
        }
        let moovParsed = MP4Box(type: "moov", children: parseBoxes(moovData, 0, moovData.count))
        let moovChildren = moovParsed.children ?? []
        let encFound = findFirst(moovChildren, where: { $0.type == "senc" || $0.type == "encv" || $0.type == "enca" }) != nil
        guard encFound else {
            // 未加密（或已解密过）→ 直接拷贝
            closeReader()
            try copyFile(src, dest)
            return dest
        }

        // 3. 逐轨收集样本表（结构异常会抛错，不崩溃）
        var allSamples: [SampleInfo] = []
        for trak in moovChildren where trak.type == "trak" {
            if let t = try buildSampleTable(trak) {
                allSamples.append(contentsOf: t)
            }
        }
        guard !allSamples.isEmpty else { throw APIError(message: "加密样本表为空") }

        // 4. 复制 src → dest，在 dest 上就地解密样本
        try copyFile(src, dest)
        let updater: FileHandle
        do { updater = try FileHandle(forUpdating: dest) } catch {
            throw APIError(message: "缓存文件无法写入")
        }
        do {
            try decryptSamples(allSamples, key: key, fileSize: fileSize, handle: updater, onProgress: onProgress)
        } catch {
            try? updater.close()
            throw error
        }

        // 5. 重写 moov 并重算 stco/co64（对齐牛牛 1.7.0 的 ffmpeg 方案：
        //    ffmpeg -decryption_key <key> -i in.mp4 -map 0:v? -map 0:a? -c copy -movflags +faststart out.mp4）
        //    旧版补 free box 撑满旧 moov 区间要求 pad == 0 || pad >= 8，个别集 pad 落在 1..7 会直接失败；
        //    改为按 ffmpeg 方式重写紧凑 moov，并把 moov 之后的所有 chunk 偏移统一减去前移量 shift，
        //    不依赖 free padding，任何 moov 尺寸都能得到合法可播的 faststart mp4。
        let newMoovRaw = rewriteMoov(moovParsed)
        let oldMoovSize = Int(moovTop.size)
        let shift = Int64(oldMoovSize - newMoovRaw.serialize().count)
        guard shift >= 0 else { throw APIError(message: "解密封装尺寸异常") }
        let moovEnd = moovTop.offset + moovTop.size
        let moovRegion = newMoovRaw.serialize(shift: shift, moovEnd: moovEnd)
        let tmpURL = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + ".tmp")
        try? fm.removeItem(at: tmpURL)
        guard fm.createFile(atPath: tmpURL.path, contents: nil) else {
            try? updater.close()
            throw APIError(message: "解密输出创建失败")
        }
        let writer: FileHandle
        do { writer = try FileHandle(forWritingTo: tmpURL) } catch {
            try? updater.close()
            try? fm.removeItem(at: tmpURL)
            throw APIError(message: "解密输出创建失败")
        }
        do {
            // [0, moovOffset)
            try copyRange(reader: updater, from: 0, length: moovTop.offset, writer: writer)
            // 新 moov（stco/co64 已按前移量重算，等价 ffmpeg -c copy -movflags +faststart）
            try writer.write(contentsOf: moovRegion)
            // [moovOffset + moovSize, fileSize)
            try copyRange(reader: updater, from: moovEnd, length: fileSize - moovEnd, writer: writer)
            try? writer.close()
            try? updater.close()
        } catch {
            try? writer.close()
            try? updater.close()
            try? fm.removeItem(at: tmpURL)
            throw error
        }
        try? fm.removeItem(at: dest)
        do { try fm.moveItem(at: tmpURL, to: dest) } catch {
            throw APIError(message: "解密输出写入失败")
        }
        // 记录解密指纹（对齐牛牛 verified-v2 缓存指纹：密钥变化即判缓存失效）
        let fp = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + ".fingerprint")
        try? keyHex.data(using: .utf8)?.write(to: fp)
        onProgress(1.0)
        return dest
    }

    // MARK: - 样本逐条解密（流式）

    private static func decryptSamples(_ samples: [SampleInfo], key: Data, fileSize: Int64,
                                       handle: FileHandle, onProgress: @escaping (Double) -> Void) throws {
        let total = samples.count
        let step = max(1, total / 50)
        var done = 0
        for s in samples {
            done += 1
            guard s.size > 0, s.offset >= 0, s.offset <= fileSize,
                  Int64(s.size) <= fileSize - s.offset else { continue }
            do {
                try handle.seek(toOffset: UInt64(s.offset))
                guard let enc = try handle.read(upToCount: s.size), enc.count == s.size else {
                    throw APIError(message: "解密读取失败")
                }
                let dec = try decryptSample(enc, key: key, iv: s.iv, subsamples: s.subsamples)
                guard dec.count == s.size else { throw APIError(message: "解密长度异常") }
                try handle.seek(toOffset: UInt64(s.offset))
                try handle.write(contentsOf: dec)
            } catch let e as APIError {
                throw e
            } catch {
                throw APIError(message: "解密写入失败")
            }
            if done % step == 0 {
                onProgress(Double(done) / Double(max(total, 1)) * 0.99)
            }
        }
    }

    private static func decryptSample(_ data: Data, key: Data, iv: Data,
                                      subsamples: [(clear: Int, protected: Int)]?) throws -> Data {
        let keyBytes = [UInt8](key)
        var ivBytes = [UInt8](iv.prefix(16))
        if ivBytes.count < 16 {
            ivBytes.append(contentsOf: [UInt8](repeating: 0, count: 16 - ivBytes.count))
        }
        guard let cryptor = makeCryptor(key: keyBytes, iv: ivBytes) else {
            throw APIError(message: "解密器初始化失败")
        }
        defer { CCCryptorRelease(cryptor) }

        let inBytes = [UInt8](data)
        var outBytes = inBytes

        if let subs = subsamples, !subs.isEmpty {
            var pos = 0
            for seg in subs {
                guard seg.clear >= 0, seg.protected >= 0 else { throw APIError(message: "加密子样本异常") }
                pos += seg.clear
                guard pos <= inBytes.count, seg.protected <= inBytes.count - pos else {
                    throw APIError(message: "加密子样本越界")
                }
                if seg.protected > 0 {
                    try ctrUpdate(cryptor, inBytes, pos, &outBytes, pos, seg.protected)
                }
                pos += seg.protected
            }
            return Data(outBytes)
        }
        if !inBytes.isEmpty {
            try ctrUpdate(cryptor, inBytes, 0, &outBytes, 0, inBytes.count)
        }
        return Data(outBytes)
    }

    private static func makeCryptor(key: [UInt8], iv: [UInt8]) -> CCCryptorRef? {
        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBufferPointer { kb in
            iv.withUnsafeBufferPointer { ib in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ib.baseAddress, kb.baseAddress, key.count,
                    nil, 0, 0, CCOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        return status == kCCSuccess ? cryptor : nil
    }

    private static func ctrUpdate(_ cryptor: CCCryptorRef, _ input: [UInt8], _ inStart: Int,
                                  _ outBytes: inout [UInt8], _ outStart: Int, _ count: Int) throws {
        guard count > 0, inStart >= 0, outStart >= 0,
              inStart + count <= input.count, outStart + count <= outBytes.count else {
            throw APIError(message: "解密缓冲区异常")
        }
        var outLen = 0
        var status = CCCryptorStatus(kCCSuccess)
        input.withUnsafeBufferPointer { ib in
            outBytes.withUnsafeMutableBufferPointer { ob in
                guard let ip = ib.baseAddress, let op = ob.baseAddress else { return }
                status = CCCryptorUpdate(cryptor, ip + inStart, count, op + outStart, count, &outLen)
            }
        }
        guard status == kCCSuccess, outLen == count else {
            throw APIError(message: "解密运算失败")
        }
    }

    // MARK: - 样本表构建

    private struct SampleInfo {
        let offset: Int64
        let size: Int
        let iv: Data
        let subsamples: [(clear: Int, protected: Int)]?
    }

    private static func buildSampleTable(_ trak: MP4Box) throws -> [SampleInfo]? {
        let children = trak.children ?? []
        // 仅处理带 senc 的加密轨
        guard let sencBox = findFirst(children, where: { $0.type == "senc" }) else { return nil }
        let senc = sencBox.payload
        guard senc.count >= 8 else { throw APIError(message: "加密索引数据损坏") }

        // tenc → 每样本 IV 长度（常见 8；也支持 16 / 常量 IV=0）
        var ivSize = 8
        var constantIV: Data? = nil
        if let tenc = findFirst(children, where: { $0.type == "tenc" })?.payload, tenc.count >= 8 {
            let per = Int(tenc[tenc.startIndex + 7])
            if per == 0 {
                if tenc.count >= 25 {
                    let cs = Int(tenc[tenc.startIndex + 24])
                    if cs > 0, tenc.count >= 25 + cs {
                        constantIV = tenc.subdata(in: 25..<(25 + cs))
                        ivSize = cs
                    }
                }
                if constantIV == nil { ivSize = 16 }
            } else if per > 0, per <= 64 {
                ivSize = per
            }
        }

        // stsz：样本大小表
        guard let stsz = findFirst(children, where: { $0.type == "stsz" })?.payload,
              stsz.count >= 12, let fixed32 = stsz.rdU32(4), let cnt32 = stsz.rdU32(8) else {
            throw APIError(message: "加密轨道样本表缺失")
        }
        let fixedSize = Int(fixed32)
        let sampleCount = Int(cnt32)
        guard sampleCount > 0, sampleCount <= 5_000_000 else { return nil }
        var sizes = [Int]()
        sizes.reserveCapacity(sampleCount)
        if fixedSize != 0 {
            sizes = [Int](repeating: fixedSize, count: sampleCount)
        } else {
            guard stsz.count >= 12 + sampleCount * 4 else { throw APIError(message: "样本大小表不完整") }
            for i in 0..<sampleCount { sizes.append(Int(stsz.rdU32(12 + 4 * i) ?? 0)) }
        }

        // stco / co64：chunk 偏移
        var chunkOffsets: [Int64] = []
        if let stco = findFirst(children, where: { $0.type == "stco" })?.payload,
           stco.count >= 8, let n32 = stco.rdU32(4) {
            let n = Int(n32)
            guard stco.count >= 8 + n * 4 else { throw APIError(message: "chunk 偏移表不完整") }
            chunkOffsets.reserveCapacity(n)
            for i in 0..<n { chunkOffsets.append(Int64(stco.rdU32(8 + 4 * i) ?? 0)) }
        } else if let co64 = findFirst(children, where: { $0.type == "co64" })?.payload,
                  co64.count >= 8, let n32 = co64.rdU32(4) {
            let n = Int(n32)
            guard co64.count >= 8 + n * 8 else { throw APIError(message: "chunk 偏移表不完整") }
            chunkOffsets.reserveCapacity(n)
            for i in 0..<n {
                let v = co64.rdU64(8 + 8 * i) ?? 0
                chunkOffsets.append(v > UInt64(Int64.max) ? Int64.max : Int64(v))
            }
        } else {
            throw APIError(message: "轨道 chunk 表缺失")
        }
        guard !chunkOffsets.isEmpty else { return nil }

        // stsc：chunk → 每 chunk 样本数
        guard let stsc = findFirst(children, where: { $0.type == "stsc" })?.payload,
              stsc.count >= 8, let runCnt32 = stsc.rdU32(4) else {
            throw APIError(message: "chunk 映射表缺失")
        }
        let runCount = Int(runCnt32)
        guard runCount > 0, stsc.count >= 8 + runCount * 12 else {
            throw APIError(message: "chunk 映射表不完整")
        }
        var runs: [(first: Int, per: Int)] = []
        runs.reserveCapacity(runCount)
        for i in 0..<runCount {
            let first = Int(stsc.rdU32(8 + 12 * i) ?? 0)
            let per = Int(stsc.rdU32(12 + 12 * i) ?? 0)
            runs.append((first, per))
        }

        // 样本文件偏移
        var offsets = [Int64]()
        offsets.reserveCapacity(sampleCount)
        var runIdx = 0
        var sampleIdx = 0
        for ci in 0..<chunkOffsets.count {
            while runIdx + 1 < runs.count && runs[runIdx + 1].first <= ci + 1 { runIdx += 1 }
            let per = max(runs[runIdx].per, 0)
            var base = chunkOffsets[ci]
            for _ in 0..<per {
                guard sampleIdx < sampleCount else { break }
                offsets.append(base)
                base += Int64(sizes[sampleIdx])
                sampleIdx += 1
            }
        }
        guard !offsets.isEmpty else { return nil }

        // senc：每样本 IV（+ 可选 subsample）
        let flags = (Int(senc[senc.startIndex + 1]) << 16)
            | (Int(senc[senc.startIndex + 2]) << 8)
            | Int(senc[senc.startIndex + 3])
        let sencCount = Int(senc.rdU32(4) ?? 0)
        var p = 8
        let n = min(sencCount, sizes.count, offsets.count)
        var samples: [SampleInfo] = []
        samples.reserveCapacity(n)
        for i in 0..<n {
            var ivData: Data
            if let c = constantIV, c.count == ivSize {
                ivData = c
            } else {
                guard ivSize > 0, ivSize <= 64, p + ivSize <= senc.count else {
                    throw APIError(message: "加密 IV 数据不完整")
                }
                ivData = senc.subdata(in: p..<(p + ivSize))
                p += ivSize
            }
            var subs: [(clear: Int, protected: Int)]? = nil
            if flags & 2 != 0 {
                guard p + 2 <= senc.count, let sc16 = senc.rdU16(p) else {
                    throw APIError(message: "加密子样本数据不完整")
                }
                let sc = Int(sc16)
                p += 2
                guard p + 6 * sc <= senc.count else {
                    throw APIError(message: "加密子样本数据不完整")
                }
                if sc > 0 {
                    var arr: [(clear: Int, protected: Int)] = []
                    arr.reserveCapacity(sc)
                    for _ in 0..<sc {
                        let cd = Int(senc.rdU16(p) ?? 0)
                        let pd = Int(senc.rdU32(p + 2) ?? 0)
                        arr.append((cd, pd))
                        p += 6
                    }
                    subs = arr
                }
            }
            var iv16 = Data(ivData.prefix(16))
            if iv16.count < 16 {
                iv16.append(Data(repeating: 0, count: 16 - iv16.count))
            }
            samples.append(SampleInfo(offset: offsets[i], size: sizes[i], iv: iv16, subsamples: subs))
        }
        guard !samples.isEmpty else { return nil }
        return samples
    }

    // MARK: - moov 重写（剥加密元数据 + 还原 stsd entry）

    private static func rewriteMoov(_ moov: MP4Box) -> MP4Box {
        var newMoov = moov
        if let ch = newMoov.children {
            newMoov.children = ch.map { $0.type == "trak" ? rewriteTrak($0) : $0 }
        }
        return newMoov
    }

    private static func rewriteTrak(_ trak: MP4Box) -> MP4Box {
        var t = trak
        guard let ch = t.children else { return t }
        t.children = ch.map { b in
            guard b.type == "mdia" else { return b }
            var mdia = b
            if let mc = mdia.children {
                mdia.children = mc.map { x in
                    guard x.type == "minf" else { return x }
                    var minf = x
                    if let fc = minf.children {
                        minf.children = fc.map { y in
                            y.type == "stbl" ? rewriteStbl(y) : y
                        }
                    }
                    return minf
                }
            }
            return mdia
        }
        return t
    }

    private static func rewriteStbl(_ stbl: MP4Box) -> MP4Box {
        var s = stbl
        if let ch = s.children {
            var kept: [MP4Box] = []
            for b in ch {
                if ["senc", "saio", "saiz", "sgpd", "sbgp"].contains(b.type) { continue }
                if b.type == "stsd" { kept.append(rewriteStsd(b)) } else { kept.append(b) }
            }
            s.children = kept
        }
        return s
    }

    private static func rewriteStsd(_ stsd: MP4Box) -> MP4Box {
        var s = stsd
        if let ch = s.children {
            s.children = ch.map { rewriteSampleEntry($0) }
        }
        return s
    }

    /// 样本条目（encv/enca）：按 sinf>frma 还原原格式并剥除 sinf
    private static func rewriteSampleEntry(_ entry: MP4Box) -> MP4Box {
        guard let subs = entry.children else { return entry }
        var e = entry
        var kept: [MP4Box] = []
        for b in subs {
            if b.type == "sinf" {
                if let frma = findFirst(b.children ?? [], where: { $0.type == "frma" }),
                   frma.payload.count >= 4,
                   let f = String(bytes: frma.payload.prefix(4), encoding: .ascii), f.count == 4 {
                    e.type = f
                }
                continue
            }
            kept.append(b)
        }
        e.children = kept
        return e
    }

    // MARK: - 文件搬运

    private static func copyFile(_ src: URL, _ dest: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        do { try fm.copyItem(at: src, to: dest) } catch {
            throw APIError(message: "缓存文件复制失败")
        }
    }

    private static func copyRange(reader: FileHandle, from start: Int64, length: Int64, writer: FileHandle) throws {
        guard length > 0 else { return }
        do { try reader.seek(toOffset: UInt64(start)) } catch {
            throw APIError(message: "文件搬运定位失败")
        }
        var remaining = length
        let chunkSize: Int64 = 1024 * 1024
        while remaining > 0 {
            let want = Int(min(chunkSize, remaining))
            guard let chunk = try reader.read(upToCount: want), !chunk.isEmpty else {
                throw APIError(message: "文件搬运中断")
            }
            try writer.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
    }

    // MARK: - 顶层结构

    private struct TopBox {
        let type: String
        let offset: Int64
        let size: Int64
        let headerSize: Int64
    }

    private struct MP4Box {
        var type: String
        var payload: Data = Data()
        var prefix: Data = Data()
        var children: [MP4Box]? = nil

        func serialize(shift: Int64 = 0, moovEnd: Int64 = 0) -> Data {
            var body = Data()
            if let shifted = shiftedChunkOffsets(shift: shift, moovEnd: moovEnd) {
                body = shifted
            } else if let ch = children {
                body.append(prefix)
                for c in ch { body.append(c.serialize(shift: shift, moovEnd: moovEnd)) }
            } else {
                body = payload
            }
            var out = Data()
            out.appendU32BE(UInt32(body.count + 8))
            out.append(contentsOf: type.utf8.prefix(4))
            out.append(body)
            return out
        }

        /// moov 缩小后 mdat 整体前移 shift 字节：重写 stco/co64 中位于旧 moov 之后的 chunk 绝对偏移
        private func shiftedChunkOffsets(shift: Int64, moovEnd: Int64) -> Data? {
            guard shift > 0 else { return nil }
            if type == "stco" {
                guard payload.count >= 8, let n32 = payload.rdU32(4) else { return nil }
                let n = Int(n32)
                guard payload.count >= 8 + n * 4 else { return nil }
                var out = Data(payload.prefix(8))
                for i in 0..<n {
                    let v = Int64(payload.rdU32(8 + 4 * i) ?? 0)
                    let nv = (v >= moovEnd) ? (v - shift) : v
                    out.appendU32BE(UInt32(nv))
                }
                return out
            }
            if type == "co64" {
                guard payload.count >= 8, let n32 = payload.rdU32(4) else { return nil }
                let n = Int(n32)
                guard payload.count >= 8 + n * 8 else { return nil }
                var out = Data(payload.prefix(8))
                for i in 0..<n {
                    let v64 = payload.rdU64(8 + 8 * i) ?? 0
                    let v = v64 > UInt64(Int64.max) ? Int64.max : Int64(v64)
                    let nv = (v >= moovEnd) ? (v - shift) : v
                    out.append(contentsOf: withUnsafeBytes(of: UInt64(nv).bigEndian) { Array($0) })
                }
                return out
            }
            return nil
        }
    }

    private static let containerTypes: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "edts", "dinf", "sinf", "schi", "udta", "mvex"
    ]

    private static func parseBoxes(_ data: Data, _ start: Int, _ end: Int, depth: Int = 0) -> [MP4Box] {
        var out: [MP4Box] = []
        guard depth < 10, start >= 0, end <= data.count, start <= end else { return out }
        var off = start
        while off + 8 <= end {
            guard let sz32 = data.rdU32(off) else { break }
            var size = Int(sz32)
            var headerSize = 8
            if size == 1 {
                guard let big = data.rdU64(off + 8), big <= UInt64(end - off) else { break }
                size = Int(big)
                headerSize = 16
            } else if size == 0 {
                size = end - off
            }
            guard size >= headerSize, off + size <= end else { break }
            let type = String(bytes: data[(off + 4)..<(off + 8)], encoding: .ascii) ?? "????"
            var box = MP4Box(type: type)
            if type == "stsd" {
                let body = data.subdata(in: (off + headerSize)..<(off + size))
                if body.count >= 8 {
                    box.prefix = body.subdata(in: 0..<8)
                    box.children = parseSampleEntries(body)
                } else {
                    box.payload = body
                }
            } else if containerTypes.contains(type) {
                box.children = parseBoxes(data, off + headerSize, off + size, depth: depth + 1)
            } else {
                box.payload = data.subdata(in: (off + headerSize)..<(off + size))
            }
            out.append(box)
            off += size
        }
        return out
    }

    /// stsd 内的样本条目：条目头 8 字节 + 固定域（视频 78 / 音频 28）之后是子 box
    private static func parseSampleEntries(_ body: Data) -> [MP4Box] {
        var entries: [MP4Box] = []
        var eo = 8
        while eo + 8 <= body.count {
            guard let esz32 = body.rdU32(eo) else { break }
            let esz = Int(esz32)
            guard esz >= 8, eo + esz <= body.count else { break }
            let et = String(bytes: body[(eo + 4)..<(eo + 8)], encoding: .ascii) ?? "????"
            var entry = MP4Box(type: et)
            var childStart = -1
            for cand in [28, 78] {
                let p = eo + 8 + cand
                guard p + 8 <= eo + esz, let csz32 = body.rdU32(p) else { continue }
                let csz = Int(csz32)
                if csz >= 8, p + csz <= eo + esz, isBoxType(body, p + 4) {
                    childStart = p
                    break
                }
            }
            if childStart >= 0 {
                entry.prefix = body.subdata(in: (eo + 8)..<childStart)
                entry.children = parseBoxes(body, childStart, eo + esz, depth: 2)
            } else {
                entry.prefix = body.subdata(in: (eo + 8)..<(eo + esz))
                entry.children = nil
            }
            entries.append(entry)
            eo += esz
        }
        return entries
    }

    private static func isBoxType(_ d: Data, _ off: Int) -> Bool {
        for i in 0..<4 {
            guard let c = d.rdU8(off + i) else { return false }
            let ok = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
                || (c >= 0x30 && c <= 0x39) || c == 0xA9 || c == 0x20
            if !ok { return false }
        }
        return true
    }

    private static func findFirst(_ boxes: [MP4Box], where pred: (MP4Box) -> Bool) -> MP4Box? {
        for b in boxes {
            if pred(b) { return b }
            if let ch = b.children, let r = findFirst(ch, where: pred) { return r }
        }
        return nil
    }

    // MARK: - 产物健康检查（旧版遗留的错位缓存自愈）

    /// 检查本地已解密的 mp4 是否健康：首样本的首个 NAL 长度/类型必须合法。
    /// 用于识别 0.1.8 及之前版本遗留的 stco 错位坏文件（moov 缩小未修正偏移 → 播放黑屏）。
    static func isHealthyMP4(at url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let fsizeRaw = try? fh.seekToEnd(), fsizeRaw > 64 else { return false }
        let fsize = Int64(fsizeRaw)
        // 扫顶层 box 找 moov
        var moovBodyOff: Int64 = -1
        var moovLen: Int64 = 0
        var off: Int64 = 0
        while off + 8 <= fsize {
            try? fh.seek(toOffset: UInt64(off))
            guard let hdr = try? fh.read(upToCount: 16), hdr.count >= 8,
                  let s32 = hdr.rdU32(0) else { break }
            var boxSize = Int64(s32)
            let type = String(bytes: hdr[4..<8], encoding: .ascii) ?? "????"
            var hdrSize: Int64 = 8
            if boxSize == 1 {
                guard hdr.count >= 16, let big = hdr.rdU64(8), big <= UInt64(Int64.max) else { break }
                boxSize = Int64(big)
                hdrSize = 16
            } else if boxSize == 0 {
                boxSize = fsize - off
            }
            guard boxSize >= hdrSize, off + boxSize <= fsize else { break }
            if type == "moov" {
                moovBodyOff = off + hdrSize
                moovLen = boxSize - hdrSize
                break
            }
            off += boxSize
        }
        guard moovBodyOff >= 0, moovLen > 0, moovLen <= 256 * 1024 * 1024 else { return false }
        try? fh.seek(toOffset: UInt64(moovBodyOff))
        guard let moovData = try? fh.read(upToCount: Int(moovLen)),
              moovData.count == Int(moovLen) else { return false }
        let children = parseBoxes(moovData, 0, moovData.count)
        guard let stsz = findFirst(children, where: { $0.type == "stsz" })?.payload,
              let stco = findFirst(children, where: { $0.type == "stco" })?.payload,
              let fixed = stsz.rdU32(4), let cnt = stsz.rdU32(8), cnt > 0,
              let nco = stco.rdU32(4), nco > 0, let firstOff = stco.rdU32(8) else { return false }
        let s0 = fixed != 0 ? Int(fixed) : Int(stsz.rdU32(12) ?? 0)
        guard s0 >= 12, Int64(firstOff) + 8 <= fsize else { return false }
        try? fh.seek(toOffset: UInt64(firstOff))
        guard let head = try? fh.read(upToCount: 8), head.count == 8,
              let len = head.rdU32(0), let b4 = head.rdU8(4) else { return false }
        let nalLen = Int(len)
        guard nalLen >= 8, nalLen <= s0 else { return false }
        let hevcType = Int((b4 >> 1) & 0x3F)
        let avcType = Int(b4 & 0x1F)
        return b4 < 0x80 && (hevcType <= 40 || (avcType >= 1 && avcType <= 23))
    }

    // MARK: - 小工具

    private static func keyFromHex(_ hex: String) -> Data? {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("0x") { s.removeFirst(2) }
        guard s.count == 32 else { return nil }
        var out = Data(capacity: 16)
        var idx = s.startIndex
        while idx < s.endIndex {
            guard let nx = s.index(idx, offsetBy: 1, limitedBy: s.endIndex), nx < s.endIndex,
                  let hi = s[idx].hexDigitValue, let lo = s[nx].hexDigitValue else { return nil }
            out.append(UInt8(hi << 4 | lo))
            idx = s.index(nx, offsetBy: 1)
        }
        return out.count == 16 ? out : nil
    }
}

// MARK: - Data 安全读取小工具（全部越界返回 nil，不崩溃）

private extension Data {
    func rdU8(_ off: Int) -> UInt8? {
        guard off >= 0, startIndex + off < endIndex else { return nil }
        return self[startIndex + off]
    }
    func rdU16(_ off: Int) -> UInt16? {
        guard off >= 0, startIndex + off + 2 <= endIndex else { return nil }
        let i = startIndex + off
        return UInt16(self[i]) << 8 | UInt16(self[i + 1])
    }
    func rdU32(_ off: Int) -> UInt32? {
        guard off >= 0, startIndex + off + 4 <= endIndex else { return nil }
        let i = startIndex + off
        return UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16
            | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }
    func rdU64(_ off: Int) -> UInt64? {
        guard let hi = rdU32(off), let lo = rdU32(off + 4) else { return nil }
        return UInt64(hi) << 32 | UInt64(lo)
    }
    mutating func appendU32BE(_ v: UInt32) {
        append(UInt8((v >> 24) & 0xFF))
        append(UInt8((v >> 16) & 0xFF))
        append(UInt8((v >> 8) & 0xFF))
        append(UInt8(v & 0xFF))
    }
}
