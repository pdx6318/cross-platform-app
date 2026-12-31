import SwiftUI

// 我的页：青少年模式开关（默认关闭）+ 本地说明，无任何登录/账号
struct MineView: View {
    @AppStorage("teenMode") private var teenMode = false

    var body: some View {
        Form {
            Section("通用") {
                Toggle("青少年模式", isOn: $teenMode)
                HStack {
                    Text("版本"); Spacer()
                    Text("1.7.0").foregroundColor(.secondary)
                }
            }
            Section("关于") {
                HStack { Text("App"); Spacer(); Text("星期几影视").foregroundColor(.secondary) }
                HStack { Text("登录"); Spacer(); Text("无需登录").foregroundColor(.secondary) }
            }
        }
        .navigationTitle("我的")
    }
}
