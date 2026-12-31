import SwiftUI
import UIKit

// MARK: - 海报加载器（自定义 URLSession：带 UA、重试、内存缓存，替代 AsyncImage）

final class PosterImageCache {
    static let shared = PosterImageCache()
    private let cache = NSCache<NSURL, UIImage>()
    private init() { cache.countLimit = 300 }

    func get(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }
    func set(_ url: URL, _ img: UIImage) { cache.setObject(img, forKey: url as NSURL) }
}

struct PosterImage: View {
    let urlString: String?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.tertiarySystemFill))
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 22))
                    .foregroundColor(.secondary)
                    .onTapGesture { failed = false; attempt += 1 }
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(urlString ?? "")#\(attempt)") { await load() }
    }

    private func load() async {
        guard let s = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, let url = URL(string: s) else {
            failed = true
            return
        }
        if let c = PosterImageCache.shared.get(url) {
            image = c
            return
        }
        image = nil
        failed = false
        // 两次尝试：首次带浏览器 UA，重试带 iOS 默认 UA（部分 CDN 校验 UA）
        let agents = [
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            nil,
        ]
        for ua in agents {
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            if let ua { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let img = UIImage(data: data) {
                PosterImageCache.shared.set(url, img)
                self.image = img
                return
            }
        }
        failed = true
    }
}

// MARK: - 通用封面卡

struct VodCard: View {
    let item: VodItem
    var width: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PosterImage(urlString: item.vodPic)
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

// MARK: - 首页一行推荐

struct HomeRowView: View {
    let row: HomeRow
    let onTap: (VodItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Txt.clean(row.title))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.primary)
                Spacer()
                if let sub = row.subTitle, !sub.isEmpty {
                    Text(Txt.clean(sub)).font(.system(size: 12)).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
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
