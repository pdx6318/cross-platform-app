import SwiftUI
import WebKit

/// WebView 容器：绑定引擎创建的独立会话 WebView；首次打开登录页
struct WebViewBox: UIViewControllerRepresentable {
    let engine: JDAccountEngine
    let autoLogin: Bool

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        let wv = engine.makeWebView()
        vc.view.addSubview(wv)
        wv.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: vc.view.topAnchor),
            wv.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor),
        ])
        if autoLogin && wv.url == nil {
            engine.openLogin()
        }
        return vc
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {}
}
