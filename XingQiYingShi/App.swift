import SwiftUI

// 屏幕翻转：全屏播放时允许旋转，其余场景锁定竖屏
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationState.shared.allowLandscape ? .allButUpsideDown : .portrait
    }
}

@main
struct XingQiYingShiApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("colorSchemeSetting") private var colorSchemeSetting = "system"
    @AppStorage("launchPass") private var launchPass = ""
    @AppStorage("incognito") private var incognito = false
    @Environment(\.scenePhase) private var scenePhase
    // 启动/后台返回锁：locked 时覆盖锁屏输入密码
    @State private var locked = false
    @State private var passInput = ""
    @State private var lockError = false
    @State private var enteredBackground = false

    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationView { HomeView() }
                    .tabItem { Label("首页", systemImage: "house.fill") }
                NavigationView { CategoryView() }
                    .tabItem { Label("分类", systemImage: "square.grid.2x2.fill") }
                NavigationView { MineView() }
                    .tabItem { Label("我的", systemImage: "person.fill") }
            }
            .navigationViewStyle(.stack)
            .tint(.red)
            .preferredColorScheme(colorScheme)
            // 启动密码锁覆盖层
            .overlay {
                if locked {
                    lockOverlay
                }
            }
            .onChange(of: scenePhase) { phase in
                switch phase {
                case .background:
                    enteredBackground = true
                    // 无痕模式：退到后台即清除痕迹（对齐安卓「关闭APP还你一身清白」）
                    if incognito {
                        HistoryStore.shared.clear()
                        PosterImageCache.shared.clear()
                        URLCache.shared.removeAllCachedResponses()
                    }
                case .active:
                    // 启动密码：首次启动或从后台返回时验证
                    if !launchPass.isEmpty && enteredBackground {
                        locked = true
                        passInput = ""
                    }
                default: break
                }
            }
            .onAppear {
                if !launchPass.isEmpty { locked = true }
            }
        }
    }

    private var colorScheme: ColorScheme? {
        switch colorSchemeSetting {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    private var lockOverlay: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 52)).foregroundColor(.red)
                Text("请输入启动密码").font(.system(size: 15)).foregroundColor(.primary)
                SecureField("密码", text: $passInput)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .frame(width: 200, height: 42)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal)
                if lockError {
                    Text("密码错误").font(.system(size: 13)).foregroundColor(.red)
                }
                Button("解锁") {
                    if passInput == launchPass {
                        locked = false
                        enteredBackground = false
                        lockError = false
                    } else {
                        lockError = true
                    }
                    passInput = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(passInput.isEmpty)
            }
        }
        .transition(.opacity)
        .zIndex(99)
    }
}
