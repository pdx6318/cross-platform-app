import SwiftUI
import AVKit

// 播放器：包一层 AVPlayerViewController，支持全屏旋转
struct PlayerView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        let player = AVPlayer(url: url)
        player.automaticallyWaitsToMinimizeStalling = true
        vc.player = player
        vc.videoGravity = .resizeAspect
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
}

struct PlayerSheet: View {
    let title: String
    let url: URL

    var body: some View {
        NavigationView {
            PlayerView(url: url)
                .ignoresSafeArea()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
    }
}
