import Foundation
import UIKit
import CommonCrypto

// 响应统一解密：AES-128-ECB/PKCS7，key = 请求 path（含 query），取前16字符不足补 '0'
enum AES {
    static func keyBytes(for path: String) -> [UInt8] {
        var chars = Array(path.utf8)
        if chars.count > 16 { chars = Array(chars.prefix(16)) }
        while chars.count < 16 { chars.append(UInt8(ascii: "0")) }
        return chars
    }

    static func decrypt(base64Body: Data, key: String) -> Data? {
        guard let cipher = Data(base64Encoded: base64Body.trimmedBase64()) else { return nil }
        let keyData = Data(keyBytes(for: key))
        let outLen = cipher.count + kCCBlockSizeAES128
        var out = Data(count: outLen)
        var moved = 0
        let status = out.withUnsafeMutableBytes { ob in
            cipher.withUnsafeBytes { cb in
                keyData.withUnsafeBytes { kb in
                    CCCrypt(CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                            kb.baseAddress, kCCKeySizeAES128,
                            nil,
                            cb.baseAddress, cipher.count,
                            ob.baseAddress, outLen,
                            &moved)
                }
            }
        }
        guard status == kCCSuccess, moved > 0 else { return nil }
        return out.prefix(moved)
    }
}

private extension Data {
    // 服务端 base64 可能夹杂空白
    func trimmedBase64() -> String {
        String(decoding: self, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: "")
    }
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class APIClient {
    static let shared = APIClient()
    // 可被备用域名替换（对齐原 App base_url 机制）
    var baseURL = URL(string: "https://nn.123xiangshang.com:35620/")!

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    private var teenMode: Bool {
        UserDefaults.standard.object(forKey: "teenMode") as? Bool ?? false
    }

    private func headers() -> [String: String] {
        let d = (UserDefaults.standard.string(forKey: "deviceID"))
            ?? { let u = UUID().uuidString; UserDefaults.standard.set(u, forKey: "deviceID"); return u }()
        return [
            "p": "android",                 // 服务端按 android 通道下发配置
            "pkg": "com.qingbian.jz",
            "t": UserDefaults.standard.string(forKey: "token") ?? "",
            "d": d,
            "v": "1.7.0",
            "y": teenMode ? "1" : "0",
            "product": "iPhone",
            "os": UIDevice.current.systemVersion,
        ]
    }

    // query 按 Android Uri.encode(q, "-![.:/,%?&=]") 的近似规则构造
    static func pathKey(path: String, query: [String: String]) -> String {
        guard !query.isEmpty else { return path }
        let allowed = CharacterSet(charactersIn: "-![.:/,%?&=]").union(.alphanumerics)
        let qs = query.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&")
        return "\(path)?\(qs)"
    }

    func get<T: Decodable>(_ type: T.Type, path: String, query: [String: String] = [:]) async throws -> T {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        for (k, v) in headers() { req.setValue(v, forHTTPHeaderField: k) }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(message: "网络错误(\((resp as? HTTPURLResponse)?.statusCode ?? -1))")
        }
        let key = Self.pathKey(path: "/\(path)", query: query)
        guard let plain = AES.decrypt(base64Body: data, key: key) else {
            throw APIError(message: "数据解密失败")
        }
        let base = try JSONDecoder().decode(BaseResp<T>.self, from: plain)
        guard base.status == 0, let payload = base.data else {
            throw APIError(message: base.msg ?? "请求失败")
        }
        return payload
    }

    /// 返回解密后的 data 原始 JSON（供 data 为数组或对象双形态的接口自行解析）
    func rawGet(path: String, query: [String: String] = [:]) async throws -> Data {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        for (k, v) in headers() { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError(message: "网络错误(\((resp as? HTTPURLResponse)?.statusCode ?? -1))")
        }
        let key = Self.pathKey(path: "/\(path)", query: query)
        guard let plain = AES.decrypt(base64Body: data, key: key) else {
            throw APIError(message: "数据解密失败")
        }
        guard let dict = try JSONSerialization.jsonObject(with: plain) as? [String: Any],
              (dict["status"] as? Int) == 0 else {
            let msg = (try? JSONDecoder().decode(BaseResp<EmptyObj>.self, from: plain))?.msg
            throw APIError(message: msg ?? "请求失败")
        }
        guard let payload = dict["data"] else { throw APIError(message: "数据为空") }
        if JSONSerialization.isValidJSONObject(payload) {
            return try JSONSerialization.data(withJSONObject: payload)
        }
        return Data()
    }
}

struct EmptyObj: Decodable {}

struct BaseResp<T: Decodable>: Decodable {
    let status: Int?
    let msg: String?
    let data: T?
}
