import Foundation
import CommonCrypto

// MARK: - KeyMp4 (CENC) 解密器
// 「星期短剧」等线路解析接口下发 type=keymp4 的加密 mp4（字节系 CDN tos-cn-v）：
// - 容器为普通 mp4（ftyp/moov/mdat），moov 结构完整 → 时长/进度条正常
// - 但视频/音频样本（mdat）按 CENC 逐样本 AES-128-CTR 加密 → AVPlayer 解不出画面（黑屏但时间轴在走）
// 加密形态（与 FFmpeg mov demuxer 的 -decryption_key 行为等价，已用样本实测验证）：
// - stsd entry 为 encv/enca，内含 sinf(schm=cenc)
// - stbl 含 senc（每样本 8 字节 IV）+ saio/saiz；sgpd/sbgp 的 roll 组不参与解密
// - 每样本：AES-128-CTR，IV16 = senc 8 字节 IV + 8 字节零，样本间独立
// 解密后重封装：mdat 样本数据替换为明文；stsd entry 按 sinf>frma 还原为原格式
// （hev1/avc1/mp4a）并剥除 sinf；stbl 剥除 senc/saio/saiz。产物 AVPlayer 可直接播放。

enum KeyMp4Decryptor {

    static func decryptIfNeeded(at src: URL, keyHex: String, dest: URL,
                                onProgress: @escaping (Double) -> Void) throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        let data = try Data(contentsOf: src)
        guard data.count > 64 else { throw APIError(message: "缓存文件损坏") }

        let key = Data(hexString: keyHex)
        guard key.count == 16 else { throw APIError(message: "解密密钥无效") }

        // 1. 解析顶层 box
        let boxes = parseBoxes(data)
        guard let moov = boxes.first(where: { $0.type == "moov" }) else {
            // 无 moov（非 mp4/未加密）→ 直接返回原文件
            try data.write(to: dest)
            return dest
        }
        let hasEnc = findBoxes(moov.children ?? [], "senc") != nil
            || findBoxes(moov.children ?? [], "encv") != nil
            || findBoxes(moov.children ?? [], "enca") != nil
        guard hasEnc else {
            try data.write(to: dest)
            return dest
        }

        // 2. 逐 track 收集样本表并解密 mdat 区间（在内存副本上改写）
        var out = data
        let traks = (moov.children ?? []).filter { $0.type == "trak" }
        var doneTracks = 0
        for trak in traks {
            try decryptTrack(trak, fileData: &out, key: key)
            doneTracks += 1
            onProgress(Double(doneTracks) / Double(max(traks.count, 1)))
        }

        // 3. 重写 moov（剥加密元数据 + 还原 stsd entry 格式）
        let newMoov = rewriteMoov(moov)
        let moovOffset = boxes.first(where: { $0.type == "moov" })!.offset
        let moovSize = Int(data.u32BE(moovOffset))
        out.replaceSubrange(moovOffset..<moovOffset+moovSize, with: newMoov.serialize())

        try out.write(to: dest)
        onProgress(1.0)
        return dest
    }

    // MARK: - 单轨样本解密

    private static func decryptTrack(_ trak: MP4Box, fileData: inout Data, key: Data) throws {
        guard let stsz = findBoxes(trak.children ?? [], "stsz"),
              let stco = findBoxes(trak.children ?? [], "stco"),
              let stsc = findBoxes(trak.children ?? [], "stsc"),
              let senc = findBoxes(trak.children ?? [], "senc") else { return }

        // stsz：样本大小表
        let p = stsz.payload
        let fixed = Int(p.u32BE(4))
        let count = Int(p.u32BE(8))
        var sizes = [Int]()
        if fixed != 0 {
            sizes = Array(repeating: fixed, count: count)
        } else {
            for i in 0..<count { sizes.append(Int(p.u32BE(12 + 4 * i))) }
        }

        // stco：chunk 偏移
        let q = stco.payload
        let chunkCount = Int(q.u32BE(4))
        var chunkOffsets = [Int]()
        for i in 0..<chunkCount { chunkOffsets.append(Int(q.u32BE(8 + 4 * i))) }

        // stsc：每 chunk 样本数
        let r = stsc.payload
        let runCount = Int(r.u32BE(4))
        var runs = [(first: Int, per: Int)]()
        for i in 0..<runCount {
            runs.append((Int(r.u32BE(8 + 12 * i)), Int(r.u32BE(12 + 12 * i))))
        }

        // senc：每样本 IV（8 字节，支持 subsample）
        let sencFlags = Int(senc.payload[1]) << 16 | Int(senc.payload[2]) << 8 | Int(senc.payload[3])
        let sencCount = Int(senc.payload.u32BE(4))
        var ivs = [Data]()
        var subsamples = [[(clear: Int, protected: Int)]]()
        var sp = 8
        for _ in 0..<min(sencCount, sizes.count) {
            let iv = senc.payload[sp..<sp+8]
            sp += 8
            var subs = [(Int, Int)]()
            if sencFlags & 2 != 0 {
                let sc = Int(senc.payload.u16BE(sp)); sp += 2
                for _ in 0..<sc {
                    let cd = Int(senc.payload.u16BE(sp))
                    let pd = Int(senc.payload.u32BE(sp + 2))
                    sp += 6
                    subs.append((cd, pd))
                }
            }
            ivs.append(Data(iv))
            subsamples.append(subs)
        }

        // 样本文件偏移
        var sampleOffsets = [Int]()
        var runIdx = 0
        var sampleIdx = 0
        for ci in 0..<chunkCount {
            while runIdx + 1 < runs.count && runs[runIdx + 1].first <= ci + 1 { runIdx += 1 }
            let per = runs[runIdx].per
            var base = chunkOffsets[ci]
            for _ in 0..<per {
                guard sampleIdx < sizes.count else { break }
                sampleOffsets.append(base)
                base += sizes[sampleIdx]
                sampleIdx += 1
            }
        }

        // 逐样本解密（就地改写文件数据）
        let n = min(min(sizes.count, sampleOffsets.count), ivs.count)
        for si in 0..<n {
            let off = sampleOffsets[si]
            let sz = sizes[si]
            guard off + sz <= fileData.count, sz > 0 else { continue }
            var iv16 = Data(ivs[si])
            if iv16.count < 16 { iv16.append(Data(repeating: 0, count: 16 - iv16.count)) }
            var chunk = Data(fileData[off..<off+sz])
            if subsamples[si].isEmpty {
                chunk = try aesCtr(chunk, key: key, iv: iv16)
            } else {
                var pos = 0
                for (cd, pd) in subsamples[si] {
                    pos += cd
                    if pd > 0, pos + pd <= chunk.count {
                        let seg = try aesCtr(chunk.subdata(in: pos..<pos+pd), key: key, iv: iv16)
                        chunk.replaceSubrange(pos..<pos+pd, with: seg)
                        pos += pd
                    }
                }
            }
            fileData.replaceSubrange(off..<off+sz, with: chunk)
        }
    }

    // AES-128-CTR 解密（FFmpeg av_aes_ctr 等价：IV16 为初值，128 位计数器递增）
    private static func aesCtr(_ data: Data, key: Data, iv: Data) throws -> Data {
        let keyBytes: [UInt8] = Array(key)
        let ivBytes: [UInt8] = Array(iv.prefix(16))
        let inBytes: [UInt8] = Array(data)
        var outBytes = [UInt8](repeating: 0, count: inBytes.count)
        let outCount = outBytes.count
        var outLen = 0
        let status: CCCryptorStatus = outBytes.withUnsafeMutableBytes { ob in
            inBytes.withUnsafeBytes { ibp in
                keyBytes.withUnsafeBytes { kbp in
                    ivBytes.withUnsafeBytes { ivp in
                        var cryptor: CCCryptorRef? = nil
                        let cr = CCCryptorCreateWithMode(
                            CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                            CCPadding(ccNoPadding), ivp.baseAddress, kbp.baseAddress, keyBytes.count,
                            nil, 0, 0, 0, &cryptor)
                        if cr != kCCSuccess { return CCCryptorStatus(cr) }
                        defer { CCCryptorRelease(cryptor) }
                        guard let c = cryptor else { return CCCryptorStatus(kCCParamError) }
                        let ur = CCCryptorUpdate(c, ibp.baseAddress, inBytes.count,
                                                 ob.baseAddress, outCount, &outLen)
                        return CCCryptorStatus(ur)
                    }
                }
            }
        }
        guard status == kCCSuccess, outLen > 0 else { throw APIError(message: "解密失败") }
        return Data(outBytes.prefix(outLen))
    }

    // MARK: - moov 重写

    private static func rewriteMoov(_ moov: MP4Box) -> MP4Box {
        var newMoov = moov
        var traks = newMoov.children ?? []
        for i in 0..<traks.count {
            traks[i] = rewriteTrak(traks[i])
        }
        newMoov.children = traks
        return newMoov
    }

    private static func rewriteTrak(_ trak: MP4Box) -> MP4Box {
        var t = trak
        var ch = t.children ?? []
        for i in 0..<ch.count {
            if ch[i].type == "mdia" {
                var mdia = ch[i]
                var mc = mdia.children ?? []
                for j in 0..<mc.count {
                    if mc[j].type == "minf" {
                        var minf = mc[j]
                        var fc = minf.children ?? []
                        for k in 0..<fc.count {
                            if fc[k].type == "stbl" {
                                fc[k] = rewriteStbl(fc[k])
                            }
                        }
                        minf.children = fc
                        mc[j] = minf
                    }
                }
                mdia.children = mc
                ch[i] = mdia
            }
        }
        t.children = ch
        return t
    }

    private static func rewriteStbl(_ stbl: MP4Box) -> MP4Box {
        var s = stbl
        var ch = s.children ?? []
        // 剥除加密元数据 box
        ch.removeAll { ["senc", "saio", "saiz", "sgpd", "sbgp"].contains($0.type) }
        // 还原 stsd entry
        for i in 0..<ch.count {
            if ch[i].type == "stsd" {
                ch[i] = rewriteStsd(ch[i])
            }
        }
        s.children = ch
        return s
    }

    private static func rewriteStsd(_ stsd: MP4Box) -> MP4Box {
        guard let children = stsd.children else { return stsd }
        var s = stsd
        var c = children
        for i in 0..<c.count {
            c[i] = rewriteSampleEntry(c[i])
        }
        s.children = c
        return s
    }

    /// 样本条目（encv/enca 等）：按 sinf>frma 还原格式并剥除 sinf
    private static func rewriteSampleEntry(_ entry: MP4Box) -> MP4Box {
        guard let children = entry.children else { return entry }
        var e = entry
        var subs = children
        // 原格式从 frma 读取
        if let sinf = subs.first(where: { $0.type == "sinf" }),
           let frma = (sinf.children ?? []).first(where: { $0.type == "frma" }),
           frma.payload.count >= 4 {
            let f = String(bytes: frma.payload[0..<4], encoding: .ascii) ?? ""
            if !f.isEmpty { e.type = f }
        }
        subs.removeAll { $0.type == "sinf" }
        e.children = subs
        return e
    }

    // MARK: - Box 解析/序列化

    struct MP4Box {
        var type: String
        var payload: Data = Data()      // 叶子数据（不含 size/type 头）
        var prefix: Data = Data()       // 容器模式下序列化在 children 之前的原始字节（stsd 头/样本条目固定域）
        var children: [MP4Box]? = nil   // 非 nil 表示容器
        var offset: Int = 0             // 原文件中的 box 起始偏移
        var headerSize: Int = 8

        func serialize() -> Data {
            var body = Data()
            if let ch = children {
                body.append(prefix)
                for c in ch { body.append(c.serialize()) }
            } else {
                body = payload
            }
            var out = Data()
            var size = UInt32(body.count + 8)
            out.appendBE32(size)
            out.append(contentsOf: type.utf8.prefix(4))
            out.append(body)
            return out
        }
    }

    private static let containerTypes: Set<String> = ["moov", "trak", "mdia", "minf", "stbl", "edts", "dinf", "sinf", "udta", "mvex"]

    private static func parseBoxes(_ data: Data, start: Int, end: Int) -> [MP4Box] {
        var out = [MP4Box]()
        var off = start
        while off + 8 <= end {
            let size = Int(data.u32BE(off))
            let t = String(bytes: data[off+4..<off+8], encoding: .ascii) ?? "????"
            if size < 8 || off + size > end { break }
            let body = data.subdata(in: (off+8)..<off+size)
            var box = MP4Box(type: t, payload: body, offset: off, headerSize: 8)
            if t == "stsd" {
                // stsd：ver/flags(4)+entry_count(4)+样本条目；条目头后还有固定域，需跳过再解析子 box
                box.prefix = body.prefix(8)
                var entries = [MP4Box]()
                var eo = 8
                while eo + 8 <= body.count {
                    let esz = Int(body.u32BE(eo))
                    guard esz >= 8, eo + esz <= body.count else { break }
                    let et = String(bytes: body[eo+4..<eo+8], encoding: .ascii) ?? "????"
                    let hdr = childHeaderOffset(body, eo, esz)
                    var e = MP4Box(type: et, offset: off)
                    e.prefix = body.subdata(in: (eo+8)..<eo+8+hdr)
                    if eo + 8 + hdr < eo + esz {
                        e.children = parseBoxes(body, start: eo+8+hdr, end: eo+esz)
                    }
                    entries.append(e)
                    eo += esz
                }
                box.children = entries
            } else if containerTypes.contains(t) {
                box.children = parseBoxes(data, start: off+8, end: off+size)
            }
            out.append(box)
            off += size
        }
        return out
    }

    /// 样本条目 body 内子 box 起始偏移（相对 entry body）：audio=28，video=78；按合法性探测
    private static func childHeaderOffset(_ body: Data, _ eo: Int, _ esz: Int) -> Int {
        for c in [28, 78] {
            let p = eo + 8 + c
            guard p + 8 <= eo + esz else { continue }
            let sz = Int(body.u32BE(p))
            if sz >= 8, p + sz <= eo + esz, isBoxType(body, p + 4) { return c }
        }
        return esz - 8 - eo // 条目内无子 box
    }

    private static func isBoxType(_ d: Data, _ off: Int) -> Bool {
        guard off + 4 <= d.count else { return false }
        for i in 0..<4 {
            let c = d[off + i]
            if !(c >= 0x41 && c <= 0x5A) && !(c >= 0x61 && c <= 0x7A) && !(c >= 0x30 && c <= 0x39)
                && c != 0xA9 { return false }
        }
        return true
    }

    private static func parseBoxes(_ data: Data) -> [MP4Box] {
        parseBoxes(data, start: 0, end: data.count)
    }

    private static func findBoxes(_ boxes: [MP4Box], _ name: String) -> MP4Box? {
        for b in boxes {
            if b.type == name { return b }
            if ["moov", "trak", "mdia", "minf", "stbl"].contains(b.type), let r = findBoxes(b.children ?? [], name) {
                return r
            }
        }
        return nil
    }
}

// MARK: - Data 小工具

extension Data {
    func u32BE(_ off: Int) -> UInt32 {
        let i = startIndex + off
        return UInt32(self[i]) << 24 | UInt32(self[i+1]) << 16 | UInt32(self[i+2]) << 8 | UInt32(self[i+3])
    }
    func u16BE(_ off: Int) -> UInt16 {
        let i = startIndex + off
        return UInt16(self[i]) << 8 | UInt16(self[i+1])
    }
    mutating func appendBE32(_ v: UInt32) {
        append(UInt8(v >> 24)); append(UInt8(v >> 16)); append(UInt8(v >> 8)); append(UInt8(v))
    }
}
