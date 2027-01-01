import Foundation

// MARK: - 基础模型（字段全部可选，容错服务端缺省）

struct VodItem: Decodable, Identifiable, Hashable {
    let vodId: Int
    let vodName: String?
    let vodPic: String?
    let vodRemarks: String?
    let vodScore: String?
    let vodBehind: String?

    var id: Int { vodId }

    enum CodingKeys: String, CodingKey {
        case vodId = "vod_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case vodRemarks = "vod_remarks"
        case vodScore = "vod_douban_score"
        case vodBehind = "vod_behind"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vodId = Self.flexInt(c, .vodId) ?? 0
        vodName = try? c.decode(String.self, forKey: .vodName)
        vodPic = try? c.decode(String.self, forKey: .vodPic)
        vodRemarks = try? c.decode(String.self, forKey: .vodRemarks)
        vodScore = try? c.decode(String.self, forKey: .vodScore)
        vodBehind = try? c.decode(String.self, forKey: .vodBehind)
    }

    /// 便捷构造（历史记录/本地数据转卡片入口用）
    init(vodId: Int, vodName: String?, vodPic: String?,
         vodRemarks: String? = nil, vodScore: String? = nil, vodBehind: String? = nil) {
        self.vodId = vodId
        self.vodName = vodName
        self.vodPic = vodPic
        self.vodRemarks = vodRemarks
        self.vodScore = vodScore
        self.vodBehind = vodBehind
    }

    static func flexInt(_ c: KeyedDecodingContainer<CodingKeys>, _ k: CodingKeys) -> Int? {
        if let i = try? c.decode(Int.self, forKey: k) { return i }
        if let s = try? c.decode(String.self, forKey: k) { return Int(s) }
        return nil
    }
}

// 首页聚合行：data[] 为多行（ids/title/row_len/type_id/sub_title/list[]）
struct HomeRow: Decodable, Identifiable {
    let title: String?
    let subTitle: String?
    let typeId: Int?
    let list: [VodItem]?
    let rowLen: Int?

    var id: String { (title ?? "") + "#" + String(typeId ?? 0) }

    enum CodingKeys: String, CodingKey {
        case title, list
        case subTitle = "sub_title"
        case typeId = "type_id"
        case rowLen = "row_len"
    }
}

// 分类
struct TypeItem: Decodable, Identifiable {
    let typeId: Int
    let typeName: String?

    var id: Int { typeId }

    enum CodingKeys: String, CodingKey {
        case typeId = "type_id"
        case typeName = "type_name"
    }
}

// 列表响应 data 可能是 {list:[...]} 或直接数组
struct VodListResp: Decodable {
    let list: [VodItem]?
    let page: Int?
    let pageCount: Int?

    enum CodingKeys: String, CodingKey {
        case list
        case page
        case pageCount = "page_count"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        list = try? c.decode([VodItem].self, forKey: .list)
        page = try? c.decode(Int.self, forKey: .page)
        pageCount = try? c.decode(Int.self, forKey: .pageCount)
    }

    init(list: [VodItem]?, page: Int?, pageCount: Int?) {
        self.list = list
        self.page = page
        self.pageCount = pageCount
    }
}

struct Episode: Decodable, Identifiable, Hashable {
    let name: String?
    let url: String?

    var id: String { (name ?? "") + "|" + (url ?? "") }
}

struct VodSource: Decodable, Identifiable, Hashable {
    let playerId: String?
    let episodes: [Episode]?

    var id: String { playerId ?? "?" }

    enum CodingKeys: String, CodingKey {
        case playerId = "player_id"
        case episodes
    }
}

/// 栏目名称表（供「我的下载」按栏目分类显示；/types 返回同样的 type_id → type_name）
enum CategoryNames {
    static let builtin: [Int: String] = [
        1: "电影", 2: "剧集", 3: "综艺", 4: "动漫", 5: "短剧",
        6: "福利", 7: "传媒", 8: "吃瓜", 9: "午夜", 10: "热舞",
        11: "直播", 12: "AI短剧", 13: "滴滴", 14: "嗒嗒",
    ]
    static func name(for id: Int?) -> String {
        guard let id = id else { return "未分类" }
        return builtin[id] ?? "栏目\(id)"
    }
}

struct VodDetail: Decodable {
    let vodId: Int?
    let typeId: Int?
    let vodName: String?
    let vodPic: String?
    let vodRemarks: String?
    let vodScore: String?
    let vodYear: String?
    let vodArea: String?
    let vodActor: String?
    let vodDirector: String?
    let vodContent: String?
    let vodClass: String?
    let sources: [VodSource]?

    enum CodingKeys: String, CodingKey {
        case vodId = "vod_id"
        case typeId = "type_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case vodRemarks = "vod_remarks"
        case vodScore = "vod_douban_score"
        case vodYear = "vod_year"
        case vodArea = "vod_area"
        case vodActor = "vod_actor"
        case vodDirector = "vod_director"
        case vodContent = "vod_content"
        case vodClass = "vod_class"
        case sources
    }
}

// /list 的 data 可能直接是数组或包一层
enum VodPayload {
    static func unwrap(_ data: Data) throws -> VodListResp {
        if let arr = try? JSONDecoder().decode([VodItem].self, from: data) {
            return VodListResp(list: arr, page: nil, pageCount: nil)
        }
        return try JSONDecoder().decode(VodListResp.self, from: data)
    }
}

// 榜单项：/rank?type_id=&order= 返回字段
struct RankItem: Decodable, Identifiable {
    let vodId: Int
    let vodName: String?
    let vodClass: String?
    let vodPic: String?
    let vodActor: String?
    let vodBlurb: String?
    let vodRemarks: String?
    let vodArea: String?
    let vodYear: String?

    var id: Int { vodId }

    enum CodingKeys: String, CodingKey {
        case vodId = "vod_id"
        case vodName = "vod_name"
        case vodClass = "vod_class"
        case vodPic = "vod_pic"
        case vodActor = "vod_actor"
        case vodBlurb = "vod_blurb"
        case vodRemarks = "vod_remarks"
        case vodArea = "vod_area"
        case vodYear = "vod_year"
    }
}
