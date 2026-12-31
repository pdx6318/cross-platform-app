import SwiftUI

@main
struct XingQiYingShiApp: App {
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
        }
    }
}
