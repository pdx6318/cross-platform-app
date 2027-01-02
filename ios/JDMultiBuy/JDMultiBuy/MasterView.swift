import SwiftUI

/// 主控页：主账号浏览器（人工下单）+ 成功检测联动 + 手动触发按钮
struct MasterView: View {
    @EnvironmentObject var model: AppModel
    @State private var masterEngine: JDAccountEngine?
    @State private var eventPublisher = NotificationCenter.default
        .publisher(for: .masterOrderSuccess)

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            if let engine = masterEngine {
                WebViewBox(engine: engine, autoLogin: true)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView("初始化主账号会话...")
                    .frame(maxHeight: .infinity)
            }
        }
        .navigationTitle("主控")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if masterEngine == nil, let master = model.store.master {
                masterEngine = model.engine(for: master)
            }
        }
        .onReceive(eventPublisher) { _ in
            model.onMasterOrderSuccess()
        }
    }

    private var statusBar: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: model.lastEvent.contains("成功") ? "checkmark.seal" : "antenna.rtl")
                    .foregroundColor(.orange)
                Text(model.lastEvent)
                    .font(.footnote)
                    .lineLimit(2)
                Spacer()
            }
            HStack {
                ForEach(model.store.followers) { f in
                    let msg = model.followerResults[f.id] ?? "监听中"
                    Text("\(f.name): \(msg)")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color(.systemGray6))
                        .cornerRadius(6)
                }
                Spacer()
                Button {
                    model.fireFollowers()
                } label: {
                    Label("手动跟随", systemImage: "bolt.horizontal")
                        .font(.footnote.bold())
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }
}
