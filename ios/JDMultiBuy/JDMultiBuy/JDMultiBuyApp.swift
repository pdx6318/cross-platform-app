import SwiftUI

@main
struct JDMultiBuyApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            TabView {
                MasterView()
                    .tabItem { Label("主控下单", systemImage: "crown") }
                    .environmentObject(model)
                FollowersView()
                    .tabItem { Label("跟随账号", systemImage: "person.3") }
                    .environmentObject(model)
                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape") }
                    .environmentObject(model)
            }
        }
    }
}
