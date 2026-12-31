import SwiftUI

// 通用封面卡
struct VodCard: View {
    let item: VodItem
    var width: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            AsyncImage(url: URL(string: item.vodPic ?? "")) { phase in
                if let img = phase.image { img.resizable().scaledToFill() }
                else { Rectangle().fill(Color.gray.opacity(0.2)) }
            }
            .frame(width: width, height: width * 1.4)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) {
                if let r = item.vodRemarks, !r.isEmpty {
                    Text(r)
                        .font(.system(size: 10))
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                        .foregroundColor(.white)
                        .padding(3)
                }
            }
            Text(item.vodName ?? "")
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            if let s = item.vodScore, !s.isEmpty {
                Text("★ \(s)").font(.system(size: 11)).foregroundColor(.orange)
            }
        }
        .frame(width: width)
    }
}

// 首页一行推荐
struct HomeRowView: View {
    let row: HomeRow
    let onTap: (VodItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(row.title ?? "")
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                if let sub = row.subTitle, !sub.isEmpty {
                    Text(sub).font(.system(size: 12)).foregroundColor(.gray)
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
