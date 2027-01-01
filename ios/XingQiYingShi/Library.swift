import SwiftUI
import UniformTypeIdentifiers
import Network
import AVFoundation
import AVKit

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

// MARK: - 网络类型检查（仅 Wi-Fi 播放/下载共用）

enum NetCheck {
    /// 当前网络是否为蜂窝（expensive）
    static func isExpensive() -> Bool {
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
}

// MARK: - 下载管理
// 与安卓版对齐：直链(mp4 等)走 URLSession 下载；m3u8(HLS) 走 AVAssetDownloadTask 离线缓存，
// 下载完成是本机 .movpkg 缓存包，AVPlayer 可直接播放，等同安卓版离线视频。

struct DownloadItem: Codable, Identifiable {
    let id: String           // vodId + epName 唯一
    let vodId: Int
    var title: String
    var epName: String
    var remoteURLString: String
    var kind: Kind = .file
    var progress: Double = 0
    var state: State = .downloading
    var localPath: String?

    enum Kind: String, Codable { case file, hls }
    enum State: String, Codable { case downloading = "下载中", done = "已完成", failed = "失败" }

    var remoteURL: URL { URL(string: remoteURLString) ?? URL(fileURLWithPath: "/dev/null") }
    var localURL: URL? {
        guard let p = localPath else { return nil }
        return URL(fileURLWithPath: p)
    }
}

final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()
    @Published var items: [DownloadItem] = []

    private let persistKey = "downloadItems"
    private var fileTasks: [String: URLSessionDownloadTask] = [:]
    private var hlsTasks: [String: AVAssetDownloadTask] = [:]
    private var fileDelegates: [String: FileDelegate] = [:]
    private var durations: [String: Double] = [:]

    private lazy var fileSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)
    }()

    private lazy var hlsSession: AVAssetDownloadURLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.xingqi.hls.download")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.allowsCellularAccess = true
        let s = AVAssetDownloadURLSession(configuration: cfg,
                                          assetDownloadDelegate: hlsDelegate,
                                          delegateQueue: nil)
        return s
    }()

    /// HLS 会话级代理（AVAssetDownloadTask 的代理只能挂在会话上，按 taskIdentifier 路由）
    private lazy var hlsDelegate: HLSDelegate = HLSDelegate(manager: self)

    init() {
        restore()
    }

    // MARK: 持久化（结构变化时写盘；进度刷新不写，避免高频 IO）

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: persistKey),
              let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        let fm = FileManager.default
        items = saved.map { it in
            var x = it
            switch x.state {
            case .done:
                if let p = x.localPath, fm.fileExists(atPath: p) {
                    x.progress = 1
                } else {
                    x.state = .failed
                    x.localPath = nil
                }
            case .downloading:
                // 上次会话的进行中任务无法跨进程恢复，标记失败可重新下载
                x.state = .failed
            default:
                break
            }
            return x
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: persistKey)
        }
    }

    private func update(_ id: String, _ mutate: (inout DownloadItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            mutate(&items[i])
        }
    }

    // MARK: 发起下载

    /// 发起下载。返回 nil=已开始；返回文案=拒绝原因（仅 Wi-Fi 限制等）
    @discardableResult
    func start(vodId: Int, title: String, epName: String, url: URL) -> String? {
        let ep = Txt.clean(epName)
        let id = "\(vodId)_\(ep)"
        if items.contains(where: { $0.id == id }) { return nil }
        // 仅允许 Wi-Fi 下载（仅限制开启后新建的任务，已有任务不受影响）
        if UserDefaults.standard.object(forKey: "wifiOnlyDownload") == nil
            || UserDefaults.standard.bool(forKey: "wifiOnlyDownload") {
            if NetCheck.isExpensive() {
                return "当前为蜂窝网络，已开启「仅允许 Wi-Fi 下载」（可在 设置-播放下载 关闭）"
            }
        }
        let isHLS = url.pathExtension.lowercased().contains("m3u8")
            || url.absoluteString.contains(".m3u8")
        let item = DownloadItem(id: id, vodId: vodId,
                                title: Txt.clean(title),
                                epName: ep,
                                remoteURLString: url.absoluteString,
                                kind: isHLS ? .hls : .file)
        items.insert(item, at: 0)
        persist()
        if isHLS {
            startHLS(id: id, url: url)
        } else {
            startFile(id: id, url: url)
        }
        return nil
    }

    /// 重新下载失败的任务
    func retry(_ item: DownloadItem) {
        items.removeAll { $0.id == item.id }
        persist()
        _ = start(vodId: item.vodId, title: item.title, epName: item.epName, url: item.remoteURL)
    }

    private func startFile(id: String, url: URL) {
        let del = FileDelegate(id: id, manager: self)
        fileDelegates[id] = del
        let task = fileSession.downloadTask(with: url)
        task.delegate = del
        fileTasks[id] = task
        task.resume()
    }

    private func startHLS(id: String, url: URL) {
        let dest = downloadDir().appendingPathComponent(safeName(id) + ".movpkg")
        try? FileManager.default.removeItem(at: dest)
        let asset = AVURLAsset(url: url, options: [:])
        guard let task = hlsSession.assetDownloadTask(
            urlAsset: asset,
            destination: dest,
            options: [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: 800_000]) else {
            DispatchQueue.main.async { self.fail(id) }
            return
        }
        hlsDelegate.route[task.taskIdentifier] = id
        hlsTasks[id] = task
        task.resume()
        // 取媒体总时长用于进度换算
        Task {
            let dur = (try? await asset.load(.duration).seconds) ?? 0
            self.durations[id] = dur > 0 ? dur : 0
        }
    }

    // MARK: 状态推进（供代理回调）

    func markWillDownload(id: String, location: URL) {
        update(id) { $0.localPath = location.path }
    }

    func markProgress(id: String, loadedSeconds: Double) {
        guard let dur = durations[id], dur > 0 else { return }
        let p = min(1.0, max(0, loadedSeconds / dur))
        update(id) { $0.progress = p }
    }

    func markDone(id: String, location: URL) {
        update(id) {
            $0.state = .done
            $0.progress = 1
            $0.localPath = location.path
        }
        hlsTasks[id] = nil
        fileTasks[id] = nil
        fileDelegates[id] = nil
        persist()
    }

    func fail(_ id: String) {
        update(id) { $0.state = .failed }
        hlsTasks[id] = nil
        fileTasks[id] = nil
        fileDelegates[id] = nil
        persist()
    }

    /// 取消（被用户主动取消）：停止任务并清理已落盘的半成品
    func cancel(_ item: DownloadItem) {
        if item.kind == .hls {
            hlsTasks[item.id]?.cancel()
            hlsTasks[item.id] = nil
        } else {
            fileTasks[item.id]?.cancel()
            fileTasks[item.id] = nil
            fileDelegates[item.id] = nil
        }
        if let p = item.localPath {
            try? FileManager.default.removeItem(atPath: p)
        }
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clearDone() {
        for it in items where it.state == .done {
            if let p = it.localPath {
                try? FileManager.default.removeItem(atPath: p)
            }
        }
        items.removeAll { $0.state == .done }
        persist()
    }

    func downloadDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func safeName(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "&", with: "_")
    }

    // MARK: - 直链下载代理（mp4 等单文件）

    final class FileDelegate: NSObject, URLSessionDownloadDelegate {
        let id: String
        let manager: DownloadManager
        init(id: String, manager: DownloadManager) { self.id = id; self.manager = manager }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            let dir = manager.downloadDir()
            let dest = dir.appendingPathComponent(manager.safeName(id) + ".mp4")
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.moveItem(at: location, to: dest)
                DispatchQueue.main.async { self.manager.markDone(id: self.id, location: dest) }
            } catch {
                DispatchQueue.main.async { self.manager.fail(self.id) }
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            DispatchQueue.main.async {
                self.manager.update(self.id) { $0.progress = p }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let e = error else { return }
            if (e as NSError).code == NSURLErrorCancelled { return }
            DispatchQueue.main.async { self.manager.fail(self.id) }
        }
    }

    // MARK: - HLS 离线缓存代理（AVAssetDownloadDelegate，会话级）

    final class HLSDelegate: NSObject, AVAssetDownloadDelegate {
        let manager: DownloadManager
        /// taskIdentifier → 业务 id
        var route: [Int: String] = [:]
        init(manager: DownloadManager) { self.manager = manager }

        private func idOf(_ task: URLSessionTask) -> String? { route[task.taskIdentifier] }

        func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                        willDownloadTo location: URL) {
            guard let id = idOf(assetDownloadTask) else { return }
            DispatchQueue.main.async { self.manager.markWillDownload(id: id, location: location) }
        }

        func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                        didLoad timeRange: CMTimeRange,
                        totalLoadedTimeRanges loadedTimeRanges: [NSValue]) {
            guard let id = idOf(assetDownloadTask) else { return }
            var total: Double = 0
            for v in loadedTimeRanges {
                if let r = v as? CMTimeRange { total += r.duration.seconds }
            }
            DispatchQueue.main.async {
                self.manager.markProgress(id: id, loadedSeconds: total)
            }
        }

        func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard let id = idOf(assetDownloadTask) else { return }
            DispatchQueue.main.async {
                self.route.removeValue(forKey: assetDownloadTask.taskIdentifier)
                self.manager.markDone(id: id, location: location)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let t = task as? AVAssetDownloadTask, let id = idOf(t) else { return }
            route.removeValue(forKey: t.taskIdentifier)
            guard let e = error else { return }
            if (e as NSError).code == NSURLErrorCancelled {
                DispatchQueue.main.async { self.manager.fail(id) } // cancel() 里已删条目，这里兜底
                return
            }
            DispatchQueue.main.async { self.manager.fail(id) }
        }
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
                                    Text("已完成 · 可离线播放")
                                        .font(.system(size: 11)).foregroundColor(.green)
                                case .failed:
                                    Text("下载失败")
                                        .font(.system(size: 11)).foregroundColor(.red)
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
                            if it.state == .failed {
                                Button {
                                    dm.retry(it)
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.system(size: 22)).foregroundColor(.red)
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

// MARK: - 本地文件播放器（离线已下载视频：mp4 / HLS .movpkg 缓存包均支持）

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
