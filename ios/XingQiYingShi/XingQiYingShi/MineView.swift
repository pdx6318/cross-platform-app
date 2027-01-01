import SwiftUI

// 我的页：观看历史 / 下载 / 青少年模式（开启直接生效；关闭需密码，默认 123456；修改密码先验证旧密码）
struct MineView: View {
    @AppStorage("teenMode") private var teenMode = false
    @AppStorage("teenPass") private var teenPass = "123456"
    @State private var askPass = false
    @State private var passInput = ""
    @State private var askChangePass = false
    @State private var oldPass = ""
    @State private var newPass = ""
    @State private var errorMsg: String?

    var body: some View {
        Form {
            Section {
                NavigationLink { HistoryView() } label: {
                    Label("观看历史", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 15))
                }
                NavigationLink { DownloadView() } label: {
                    Label("我的下载", systemImage: "arrow.down.circle")
                        .font(.system(size: 15))
                }
            } header: {
                Text("常用功能")
            }
            Section {
                Toggle("青少年模式", isOn: teenBinding)
                if teenMode {
                    Text("已开启：敏感栏目已隐藏，关闭需密码")
                        .font(.system(size: 12)).foregroundColor(.secondary)
                }
                Button("修改关闭密码") { oldPass = ""; newPass = ""; askChangePass = true }
                    .font(.system(size: 14))
            } header: {
                Text("通用")
            }
        }
        .navigationTitle("我的")
        // 关闭青少年模式：密码确认
        .alert("关闭青少年模式", isPresented: $askPass) {
            SecureField("请输入密码", text: $passInput)
            Button("确定") {
                if passInput == teenPass {
                    teenMode = false
                } else {
                    errorMsg = "密码错误，默认密码为 123456"
                }
                passInput = ""
            }
            Button("取消", role: .cancel) { passInput = "" }
        } message: {
            Text("请输入密码以关闭青少年模式")
        }
        // 修改密码：先验证旧密码
        .alert("修改关闭密码", isPresented: $askChangePass) {
            SecureField("旧密码", text: $oldPass)
            TextField("新密码（4-12位）", text: $newPass)
                .keyboardType(.numberPad)
            Button("保存") {
                let op = oldPass.trimmingCharacters(in: .whitespaces)
                guard op == teenPass else {
                    errorMsg = "旧密码错误"
                    return
                }
                let np = newPass.trimmingCharacters(in: .whitespaces)
                if np.count >= 4 && np.count <= 12 {
                    teenPass = np
                    errorMsg = "密码已更新"
                } else {
                    errorMsg = "新密码需为 4-12 位字符"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先输入当前密码验证通过后设置新密码")
        }
        // 结果提示
        .alert(errorMsg ?? "", isPresented: Binding(
            get: { errorMsg != nil },
            set: { if !$0 { errorMsg = nil } }
        )) {
            Button("好的", role: .cancel) {}
        }
    }

    private var teenBinding: Binding<Bool> {
        Binding(
            get: { teenMode },
            set: { nv in
                if nv {
                    teenMode = true
                } else {
                    passInput = ""
                    askPass = true
                }
            }
        )
    }
}
