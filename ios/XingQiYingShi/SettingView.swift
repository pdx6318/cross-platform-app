import SwiftUI
import Network

// MARK: - 设置页（对齐安卓版：深色模式/无痕模式/青少年模式/启动密码/播放下载/缓存管理）

struct SettingView: View {
    @AppStorage("colorSchemeSetting") private var colorSchemeSetting = "system"   // system / light / dark
    @AppStorage("incognito") private var incognito = false
    @AppStorage("teenMode") private var teenMode = false
    @AppStorage("launchPass") private var launchPass = ""
    @AppStorage("wifiOnlyDownload") private var wifiOnlyDownload = true
    @AppStorage("rememberLastLine") private var rememberLastLine = true
    @AppStorage("autoFullscreen") private var autoFullscreen = false

    var body: some View {
        Form {
            Section {
                NavigationLink { DarkModeView() } label: {
                    settingRow("深色模式", sub: schemeText, icon: "moon.circle.fill")
                }
                Toggle(isOn: $incognito) {
                    settingRow("无痕模式", sub: "默认关闭，开启后关闭APP还你一身清白", icon: "eye.slash.circle.fill", isToggle: true)
                }
                NavigationLink { TeenModeView() } label: {
                    settingRow("青少年模式", sub: teenMode ? "已开启，未成年请勿关闭。" : "默认开启，未成年请勿关闭。", icon: "figure.and.child.holdinghands")
                }
                NavigationLink { LaunchPassView() } label: {
                    settingRow("启动密码", sub: launchPass.isEmpty ? "设置启动和后台返回密码" : "已设置启动和后台返回密码", icon: "lock.circle.fill")
                }
                NavigationLink { PlayDownloadView() } label: {
                    settingRow("播放下载", sub: "调整播放和下载选项", icon: "arrow.down.circle.fill")
                }
                NavigationLink { CacheManageView() } label: {
                    settingRow("缓存管理", sub: "清理本机缓存，释放空间", icon: "trash.circle.fill")
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.red)
    }

    private var schemeText: String {
        switch colorSchemeSetting {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    @ViewBuilder
    private func settingRow(_ title: String, sub: String, icon: String, isToggle: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundColor(.red)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16)).foregroundColor(.primary)
                Text(sub).font(.system(size: 12)).foregroundColor(.secondary)
            }
            if !isToggle { Spacer() }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 深色模式

struct DarkModeView: View {
    @AppStorage("colorSchemeSetting") private var colorSchemeSetting = "system"

    var body: some View {
        Form {
            Section("界面配色") {
                Picker("深色模式", selection: $colorSchemeSetting) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.inline)
            }
            Section {
                Text("选择「深色」后界面始终为深色；「跟随系统」跟随手机系统设置自动切换。")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
        }
        .navigationTitle("深色模式")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 青少年模式（原「我的」里的逻辑整体迁入）

struct TeenModeView: View {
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
                Toggle("青少年模式", isOn: teenBinding)
                Text("开启后隐藏敏感栏目，关闭需输入密码（默认 123456）。")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
            Section {
                Button("修改关闭密码") { oldPass = ""; newPass = ""; askChangePass = true }
                    .font(.system(size: 14))
            }
        }
        .navigationTitle("青少年模式")
        .navigationBarTitleDisplayMode(.inline)
        .alert("关闭青少年模式", isPresented: $askPass) {
            SecureField("请输入密码", text: $passInput)
            Button("确定") {
                if passInput == teenPass { teenMode = false }
                else { errorMsg = "密码错误，默认密码为 123456" }
                passInput = ""
            }
            Button("取消", role: .cancel) { passInput = "" }
        } message: { Text("请输入密码以关闭青少年模式") }
        .alert("修改关闭密码", isPresented: $askChangePass) {
            SecureField("旧密码", text: $oldPass)
            TextField("新密码（4-12位）", text: $newPass).keyboardType(.numberPad)
            Button("保存") {
                guard oldPass.trimmingCharacters(in: .whitespaces) == teenPass else {
                    errorMsg = "旧密码错误"; return
                }
                let np = newPass.trimmingCharacters(in: .whitespaces)
                if np.count >= 4 && np.count <= 12 {
                    teenPass = np; errorMsg = "密码已更新"
                } else { errorMsg = "新密码需为 4-12 位字符" }
            }
            Button("取消", role: .cancel) {}
        } message: { Text("请先输入当前密码验证通过后设置新密码") }
        .alert(errorMsg ?? "", isPresented: Binding(
            get: { errorMsg != nil },
            set: { if !$0 { errorMsg = nil } }
        )) { Button("好的", role: .cancel) {} }
    }

    private var teenBinding: Binding<Bool> {
        Binding(get: { teenMode }, set: { nv in
            if nv { teenMode = true }
            else { passInput = ""; askPass = true }
        })
    }
}

// MARK: - 启动密码（启动 + 后台返回验证）

struct LaunchPassView: View {
    @AppStorage("launchPass") private var launchPass = ""
    @AppStorage("teenPass") private var teenPass = "123456"
    @State private var newPass = ""
    @State private var confirmPass = ""
    @State private var oldPass = ""
    @State private var errorMsg: String?

    var body: some View {
        Form {
            if launchPass.isEmpty {
                Section("设置启动密码") {
                    SecureField("新密码（4-12位）", text: $newPass).keyboardType(.numberPad)
                    SecureField("确认新密码", text: $confirmPass).keyboardType(.numberPad)
                    Button("启用") {
                        let np = newPass.trimmingCharacters(in: .whitespaces)
                        guard np.count >= 4, np.count <= 12 else { errorMsg = "密码需为 4-12 位"; return }
                        guard np == confirmPass.trimmingCharacters(in: .whitespaces) else { errorMsg = "两次输入不一致"; return }
                        launchPass = np
                        errorMsg = "启动密码已启用"
                    }
                }
            } else {
                Section("关闭启动密码") {
                    SecureField("输入当前密码", text: $oldPass).keyboardType(.numberPad)
                    Button("关闭") {
                        if oldPass.trimmingCharacters(in: .whitespaces) == launchPass {
                            launchPass = ""
                            errorMsg = "已关闭启动密码"
                        } else {
                            errorMsg = "密码错误"
                        }
                    }
                }
            }
            Section {
                Text("设置后每次打开APP或从后台返回时需输入密码。")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
        }
        .navigationTitle("启动密码")
        .navigationBarTitleDisplayMode(.inline)
        .alert(errorMsg ?? "", isPresented: Binding(
            get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } }
        )) { Button("好的", role: .cancel) {} }
    }
}

// MARK: - 播放下载选项

struct PlayDownloadView: View {
    @AppStorage("wifiOnlyDownload") private var wifiOnlyDownload = true
    @AppStorage("rememberLastLine") private var rememberLastLine = true
    @AppStorage("autoFullscreen") private var autoFullscreen = false

    var body: some View {
        Form {
            Section {
                Toggle("仅 Wi-Fi 下载", isOn: $wifiOnlyDownload)
                Text("开启后蜂窝网络下不进行视频下载。")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
            Section {
                Toggle("记住上次选择的线路", isOn: $rememberLastLine)
            }
            Section {
                Toggle("点击播放直接进入全屏", isOn: $autoFullscreen)
            }
        }
        .navigationTitle("播放下载")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 缓存管理

struct CacheManageView: View {
    @State private var cacheSize: String = "计算中…"
    @State private var msg: String?

    var body: some View {
        Form {
            Section {
                HStack { Text("当前缓存占用"); Spacer(); Text(cacheSize).foregroundColor(.secondary) }
                Button("清理缓存") {
                    URLCache.shared.removeAllCachedResponses()
                    PosterImageCache.shared.clear()
                    msg = "缓存已清理"
                    calc()
                }
                .foregroundColor(.red)
            }
            Section {
                Text("缓存包括网页与图片临时文件，清理不影响观看历史与已下载视频。")
                    .font(.system(size: 12)).foregroundColor(.secondary)
            }
        }
        .navigationTitle("缓存管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { calc() }
        .alert(msg ?? "", isPresented: Binding(
            get: { msg != nil }, set: { if !$0 { msg = nil } }
        )) { Button("好的", role: .cancel) {} }
    }

    private func calc() {
        let mem = URLCache.shared.currentMemoryUsage
        let disk = URLCache.shared.currentDiskUsage
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var files: Int64 = 0
        if let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let f as URL in en {
                files += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { Int64($0) }) ?? 0
            }
        }
        let total = Int64(mem) + Int64(disk) + files
        cacheSize = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
