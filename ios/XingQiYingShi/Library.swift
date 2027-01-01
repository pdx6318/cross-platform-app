import SwiftUI
import UniformTypeIdentifiers
import Network

// MARK: - 观看历史存储

struct HistoryItem: Codable, Identifiable {
    let vodId: Int
    var title: String
    var pic: String
    var lineName: String
    var epName: String
    var time: Date

    var id: String { "\(vodId)" }
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    private let key = "watchHistory"
    @Published var items: [HistoryItem] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([HistoryItem].self, from: data) {
            items = saved
        }
    }

    /// 记录一次播放：同一部片只保留最新一条，置顶，上限 100 条；无痕模式下不记录
    func record(vodId: Int, title: String, pic: String?, lineName: String, epName: String) {
        if UserDefaults.standard.bool(forKey: "incognito") { return }
        let it = HistoryItem(vodId: vodId,
                             title: Txt.clean(title),
                             pic: pic ?? "",
                             lineName: Txt.clean(lineName),
                             epName: Txt.clean(epName),
                             time: Date())
        items.removeAll { $0.vodId == vodId }
        items.insert(it, at: 0)
        if items.count > 100 { items = Array(items.prefix(100)) }
        persist()
    }

    func remove(at offsets: IndexSet) {
        items.remove(atOffsets: offsets)
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - 下载管理（ObservableObject + URLSession 后台下载）

struct DownloadItem: Identifiable {
    let id: String           // vodId + epName 唯一
    let vodId: Int
    var title: String
    var epName: String
    var remoteURL: URL
    var progress: Double = 0
    var state: State = .downloading
    var localURL: URL?

    enum State: String { case downloading = "下载中", done = "已完成", failed = "失败" }
}

final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    @Published var items: [DownloadItem] = []

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)
    }()
    private var delegates: [String: TaskDelegate] = [:]

    final class TaskDelegate: NSObject, URLSessionDownloadDelegate {
        let id: String
        let manager: DownloadManager
        init(id: String, manager: DownloadManager) { self.id = id; self.manager = manager }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let dir = manager.downloadDir()
            let safe = id.replacingOccurrences(of: "/", with: "_")
            let dest = dir.appendingPathComponent(safe + ".mp4")
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: location, to: dest)
                DispatchQueue.main.async {
                    if let i = self.manager.items.firstIndex(where: { $0.id == self.id }) {
                        self.manager.items[i].state = .done
                        self.manager.items[i].localURL = dest
                        self.manager.items[i].progress = 1
                    }
                }
            } catch {
                self.fail()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            DispatchQueue.main.async {
                if let i = self.manager.items.firstIndex(where: { $0.id == self.id }) {
                    self.manager.items[i].progress = p
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let _ = error else { return }
            self.fail()
        }

        private func fail() {
            DispatchQueue.main.async {
                if let i = self.manager.items.firstIndex(where: { $0.id == self.id }) {
                    self.manager.items[i].state = .failed
                }
            }
        }
    }

    /// 发起下载。返回 nil=已开始；返回文案=拒绝原因（m3u8 不支持 / 仅 Wi-Fi 限制）
    @discardableResult
    func start(vodId: Int, title: String, epName: String, url: URL) -> String? {
        let ep = Txt.clean(epName)
        let id = "\(vodId)_\(ep)"
        if items.contains(where: { $0.id == id }) { return nil }
        if url.pathExtension.lowercased().contains("m3u8") || url.absoluteString.contains(".m3u8") {
            return "该格式（m3u8）暂不支持下载，请播放在线观看"
        }
        // 仅 Wi-Fi 下载检查（默认开启）
        if UserDefaults.standard.object(forKey: "wifiOnlyDownload") == nil || UserDefaults.standard.bool(forKey: "wifiOnlyDownload") {
            if isExpensiveNetwork() {
                return "蜂窝网络下不进行下载（可在 设置-播放下载 关闭「仅 Wi-Fi 下载」）"
            }
        }
        let item = DownloadItem(id: id, vodId: vodId, title: Txt.clean(title),
                                epName: ep, remoteURL: url)
        items.insert(item, at: 0)
        let del = TaskDelegate(id: id, manager: self)
        delegates[id] = del
        let task = session.downloadTask(with: url)
        task.delegate = del
        tasks[id] = task
        task.resume()
        return nil
    }

    /// 当前网络是否为蜂窝（expensive）
    private func isExpensiveNetwork() -> Bool {
        let monitor = NWPathMonitor()
        let sem = DispatchSemaphore(value: 0)
        var expensive = false
        monitor.pathUpdateHandler = { path in
            expensive = path.isExpensive
            sem.signal()
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        _ = sem.wait(timeout: .now() + 2)
        monitor.cancel()
        return expensive
    }

    func cancel(_ item: DownloadItem) {
        tasks[item.id]?.cancel()
        tasks[item.id] = nil
        delegates[item.id] = nil
        items.removeAll { $0.id == item.id }
    }

    func clearDone() {
        for it in items where it.state == .done {
            if let u = it.localURL { try? FileManager.default.removeItem(at: u) }
        }
        items.removeAll { $0.state == .done }
    }

    func downloadDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - 观看历史页

struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if store.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 40)).foregroundColor(.secondary)
                    Text("还没有观看记录").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.items) { h in
                        NavigationLink {
                            DetailView(vodId: h.vodId, title: h.title)
                        } label: {
                            HStack(spacing: 12) {
                                PosterImage(urlString: h.pic, placeholderText: h.title)
                                    .frame(width: 72, height: 100)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(h.title).font(.system(size: 15, weight: .medium))
                                        .foregroundColor(.primary).lineLimit(2)
                                    if !h.lineName.isEmpty || !h.epName.isEmpty {
                                        Text([h.lineName, h.epName].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.system(size: 12)).foregroundColor(.red).lineLimit(1)
                                    }
                                    Text(h.time.formatted(.dateTime.month().day().hour().minute()))
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { store.remove(at: $0) }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("观看历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.items.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { store.clear() }
                        .font(.system(size: 14)).foregroundColor(.red)
                }
            }
        }
    }
}

// MARK: - 下载管理页

struct DownloadView: View {
    @ObservedObject private var dm = DownloadManager.shared

    var body: some View {
        Group {
            if dm.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 40)).foregroundColor(.secondary)
                    Text("暂无下载任务").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(dm.items) { it in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(it.title).font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.primary).lineLimit(2)
                                Text(it.epName.isEmpty ? "正片" : it.epName)
                                    .font(.system(size: 12)).foregroundColor(.secondary)
                                switch it.state {
                                case .downloading:
                                    ProgressView(value: it.progress)
                                        .progressViewStyle(.linear).tint(.red)
                                    Text(String(format: "下载中 %.0f%%", it.progress * 100))
                                        .font(.system(size: 11)).foregroundColor(.secondary)
                                case .done:
                                    Text("已完成 · 可离线播放").font(.system(size: 11)).foregroundColor(.green)
                                case .failed:
                                    Text("下载失败").font(.system(size: 11)).foregroundColor(.red)
                                }
                            }
                            Spacer()
                            if it.state == .done, let u = it.localURL {
                                NavigationLink {
                                    LocalPlayerView(fileURL: u, title: it.title)
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 30)).foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            if it.state == .downloading {
                                Button {
                                    dm.cancel(it)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 22)).foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("我的下载")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if dm.items.contains(where: { $0.state == .done }) {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清除已完成") { dm.clearDone() }
                        .font(.system(size: 14)).foregroundColor(.red)
                }
            }
        }
    }
}

// MARK: - 本地文件播放器（离线已下载视频）

struct LocalPlayerView: View {
    let fileURL: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            PlayerView(url: fileURL)
                .ignoresSafeArea()
            HStack(spacing: 6) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                Text(title).font(.system(size: 15, weight: .medium)).foregroundColor(.white).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .background(LinearGradient(colors: [.black.opacity(0.55), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea(edges: .top))
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
    }
}
