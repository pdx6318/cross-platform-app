import SwiftUI

@main
struct CrossAppApp: App {
    init() {
        BackgroundProbe.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
