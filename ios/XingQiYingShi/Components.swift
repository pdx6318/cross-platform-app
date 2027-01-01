import SwiftUI
import UIKit

// MARK: - 海报加载器（自定义 URLSession：多 UA 回退、http→https 升级、Referer、自动重试、内存缓存）
// 服务端图源可能整批死链（安卓同样加载不出）→ 失败时降级为首字占位卡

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
                if let ch = (placeholderText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).first {
                    Text(String(ch))
                        .font(.system(size: 30, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.6))
                }
                // 点击重试
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { failed = false; attempt += 1 }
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

        // UA 顺序：先安卓 okhttp（部分图床只放行移动 App UA），再 iOS 浏览器 UA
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

// MARK: - 通用封面卡

struct VodCard: View {
    let item: VodItem
    var width: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PosterImage(urlString: item.vodPic, placeholderText: item.vodName)
                .frame(width: width, height: width * 1.4)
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
            Text(Txt.clean(item.vodName))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
            if let s = item.vodScore, !s.isEmpty {
                Text("★ \(s)").font(.system(size: 11)).foregroundColor(.orange)
            }
        }
        .frame(width: width)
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
