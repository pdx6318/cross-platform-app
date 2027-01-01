import SwiftUI
import AVKit
import AVFoundation

// 播放器：可嵌入（详情页顶部）也可全屏覆盖使用
// - headers：解析接口下发的 Referer/UA 等防盗链请求头
// - paused：由外部控制暂停/恢复（进全屏时暂停内嵌实例，退全屏恢复），只在布尔变化时干预，不干扰用户手动暂停
struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    var headers: [String: String] = [:]
    var paused = false

    final class Coord {
        var lastPaused = false
    }
    func makeCoordinator() -> Coord { Coord() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        vc.player = player
        vc.videoGravity = .resizeAspect
        vc.showsPlaybackControls = true
        context.coordinator.lastPaused = paused
        if !paused { player.playImmediately(atRate: 1.0) }
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        guard let p = vc.player else { return }
        if context.coordinator.lastPaused != paused {
            context.coordinator.lastPaused = paused
            if paused { p.pause() } else { p.play() }
        }
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coord) {
        vc.player?.pause()
        vc.player = nil
    }
}

// 全屏沉浸播放（对齐安卓：黑底、无状态栏、自带控制条、返回按钮）
struct FullScreenPlayer: View {
    let title: String
    let url: URL
    var headers: [String: String] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            PlayerView(url: url, headers: headers)
                .ignoresSafeArea()

            // 顶部返回条（半透明，覆盖在播放器上）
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
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .background(
                LinearGradient(colors: [.black.opacity(0.55), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .top)
            )
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}
