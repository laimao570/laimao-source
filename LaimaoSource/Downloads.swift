import Foundation

/// 一条下载记录（进行中/暂停/完成/失败都保留，重启 App 还在）。
struct DownloadRecord: Codable, Hashable, Identifiable {
    enum State: String, Codable {
        case downloading, paused, completed, failed
        var label: String {
            switch self {
            case .downloading: return "下载中"
            case .paused: return "已暂停"
            case .completed: return "已下载"
            case .failed: return "下载失败"
            }
        }
    }

    /// 直链即 id：同一链接不重复下
    var id: String { url }
    var url: String
    var name: String
    var version: String?
    var iconUrl: String?
    var fileName: String
    var state: State
    var bytesWritten: Int64
    var totalBytes: Int64
    var errorMessage: String?
    var createdAt: Date

    var progress: Double {
        totalBytes > 0 ? min(1, Double(bytesWritten) / Double(totalBytes)) : 0
    }
}

/// 应用内下载：URLSession 后台队列下载，不占主线程；
/// 进度回调节流发布（约 4 次/秒），大文件/大源场景不卡界面。
/// 断点续传：暂停时保存 resumeData，继续时用它恢复；
/// 服务器不支持 Range 时系统会自动从头下（界面如实显示进度回退）。
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var records: [DownloadRecord] = []
    /// 实时速度（字节/秒），仅下载中条目有
    @Published private(set) var speeds: [String: Double] = [:]

    private var tasks: [String: URLSessionDownloadTask] = [:]
    /// 自动重试次数（网络中断类错误）：最多 3 次，断点续传
    private var retryCounts: [String: Int] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var lastPublish: [String: Date] = [:]
    private var lastSample: [String: (bytes: Int64, at: Date)] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private var downloadsDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var recordsFile: URL { downloadsDir.appendingPathComponent("records.json") }

    func fileURL(for record: DownloadRecord) -> URL {
        downloadsDir.appendingPathComponent(record.fileName)
    }

    private func resumeDataURL(for record: DownloadRecord) -> URL {
        downloadsDir.appendingPathComponent(record.fileName + ".resume")
    }

    override init() {
        super.init()
        loadRecords()
    }

    // MARK: - 对外操作

    func record(forUrl url: String?) -> DownloadRecord? {
        guard let url else { return nil }
        return records.first(where: { $0.url == url })
    }

    func start(app: CatalogApp, urlString: String, version: String?) {
        guard let url = URL(string: urlString) else { return }
        if let existing = record(forUrl: urlString) {
            switch existing.state {
            case .downloading, .completed: return
            case .paused, .failed: resume(existing); return
            }
        }
        let record = DownloadRecord(
            url: urlString,
            name: app.name,
            version: version ?? app.version,
            iconUrl: app.iconUrl,
            fileName: Self.fileName(name: app.name, version: version ?? app.version, url: url),
            state: .downloading,
            bytesWritten: 0,
            totalBytes: app.sizeBytes ?? 0,
            errorMessage: nil,
            createdAt: Date()
        )
        records.insert(record, at: 0)
        saveRecords()
        let task = session.downloadTask(with: url)
        task.taskDescription = urlString
        tasks[urlString] = task
        task.resume()
    }

    func pause(_ record: DownloadRecord) {
        retryTasks[record.url]?.cancel()
        retryTasks[record.url] = nil
        guard let task = tasks[record.url] else {
            update(record.url) { $0.state = .paused }
            return
        }
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self else { return }
            if let data, let current = self.record(forUrl: record.url) {
                try? data.write(to: self.resumeDataURL(for: current))
            }
            DispatchQueue.main.async {
                self.tasks[record.url] = nil
                self.speeds[record.url] = nil
                self.update(record.url) { $0.state = .paused }
            }
        })
    }

    func resume(_ record: DownloadRecord) {
        retryCounts[record.url] = 0
        retryTasks[record.url]?.cancel()
        retryTasks[record.url] = nil
        let resumeURL = resumeDataURL(for: record)
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resumeURL), !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else if let url = URL(string: record.url) {
            task = session.downloadTask(with: url)
        } else {
            return
        }
        task.taskDescription = record.url
        tasks[record.url] = task
        update(record.url) { $0.state = .downloading; $0.errorMessage = nil }
        task.resume()
    }

    /// 真正建任务（手动继续与自动重试共用；重试不重置次数）
    private func startTask(for record: DownloadRecord) {
        let resumeURL = resumeDataURL(for: record)
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resumeURL), !data.isEmpty {
            task = session.downloadTask(withResumeData: data)
        } else if let url = URL(string: record.url) {
            task = session.downloadTask(with: url)
        } else {
            return
        }
        task.taskDescription = record.url
        tasks[record.url] = task
        update(record.url) { $0.state = .downloading }
        task.resume()
    }

    /// 取消并删除（文件+续传数据+记录一起清）
    func remove(_ record: DownloadRecord) {
        retryTasks[record.url]?.cancel()
        retryTasks[record.url] = nil
        retryCounts[record.url] = nil
        tasks[record.url]?.cancel()
        tasks[record.url] = nil
        speeds[record.url] = nil
        try? FileManager.default.removeItem(at: fileURL(for: record))
        try? FileManager.default.removeItem(at: resumeDataURL(for: record))
        records.removeAll(where: { $0.url == record.url })
        saveRecords()
    }

    // MARK: - 持久化

    private func loadRecords() {
        guard let data = try? Data(contentsOf: recordsFile),
              let decoded = try? JSONDecoder().decode([DownloadRecord].self, from: data) else { return }
        records = decoded.map { record in
            var record = record
            // 上次退出时还在下的，重启后标暂停（有续传数据可继续，没有就重下）
            if record.state == .downloading { record.state = .paused }
            if record.state == .completed,
               !FileManager.default.fileExists(atPath: fileURL(for: record).path) {
                record.state = .failed
                record.errorMessage = "文件已被删除，可重新下载"
            }
            return record
        }
    }

    private func saveRecords() {
        let snapshot = records
        let file = recordsFile
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: file, options: .atomic)
            }
        }
    }

    private func update(_ url: String, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.url == url }) else { return }
        change(&records[index])
        saveRecords()
    }

    static func fileName(name: String, version: String?, url: URL) -> String {
        let base = url.lastPathComponent
        if base.lowercased().hasSuffix(".ipa"), !base.isEmpty { return base }
        let safe = name.replacingOccurrences(
            of: "[/\\\\:*?\"<>|]", with: "-", options: .regularExpression)
        let suffix = version.map { "-\($0)" } ?? ""
        return "\(safe)\(suffix).ipa"
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let url = downloadTask.taskDescription else { return }
        let now = Date()
        // 节流：最多约 2 次/秒刷界面，下载本身在后台队列跑
        if let last = lastPublish[url], now.timeIntervalSince(last) < 0.5,
           totalBytesWritten < totalBytesExpectedToWrite {
            return
        }
        lastPublish[url] = now
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let sample = self.lastSample[url] {
                let dt = now.timeIntervalSince(sample.at)
                if dt > 0 {
                    self.speeds[url] = Double(totalBytesWritten - sample.bytes) / dt
                }
            }
            self.lastSample[url] = (totalBytesWritten, now)
            // 进度只改内存不落盘：之前每 0.25 秒编码写一次 records.json，
            // 滑动时跟界面抢资源；状态变化时才持久化
            if let index = self.records.firstIndex(where: { $0.url == url }) {
                self.records[index].bytesWritten = totalBytesWritten
                if totalBytesExpectedToWrite > 0 {
                    self.records[index].totalBytes = totalBytesExpectedToWrite
                }
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let url = downloadTask.taskDescription,
              let record = record(forUrl: url) else { return }
        let destination = fileURL(for: record)
        try? FileManager.default.removeItem(at: destination)
        // 校验真是 IPA（zip 头 PK）：下到错误页/截断文件不冒充完成
        let header = (try? FileHandle(forReadingFrom: location).readData(ofLength: 2)) ?? Data()
        guard header == Data([0x50, 0x4B]) else {
            DispatchQueue.main.async { [weak self] in
                self?.tasks[url] = nil
                self?.speeds[url] = nil
                self?.update(url) {
                    $0.state = .failed
                    $0.errorMessage = "下载到的文件不对（可能链接失效），换个版本或稍后重试"
                }
            }
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)??.int64Value
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.tasks[url] = nil
                self.speeds[url] = nil
                self.retryCounts[url] = nil
                try? FileManager.default.removeItem(at: self.resumeDataURL(for: record))
                self.update(url) {
                    $0.state = .completed
                    if let size { $0.bytesWritten = size; $0.totalBytes = size }
                    $0.errorMessage = nil
                }
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.update(url) {
                    $0.state = .failed
                    $0.errorMessage = "保存文件失败，检查存储空间后重试"
                }
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error, let url = task.taskDescription else { return }
        let nsError = error as NSError
        // 暂停走 cancel(byProducingResumeData)，这里的取消错误不用报失败
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        if let data = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           let record = record(forUrl: url) {
            try? data.write(to: resumeDataURL(for: record))
        }
        // 网络中断类错误自动重试+断点续传（最多 3 次，间隔递增），
        // 不把英文原始报错甩给用户；真失败才报中文人话
        let transientCodes: Set<Int> = [
            NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut,
            NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
            NSURLErrorDNSLookupFailed, NSURLErrorCannotFindHost,
        ]
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tasks[url] = nil
            self.speeds[url] = nil
            let attempt = (self.retryCounts[url] ?? 0) + 1
            if nsError.domain == NSURLErrorDomain,
               transientCodes.contains(nsError.code), attempt <= 3,
               let record = self.record(forUrl: url) {
                self.retryCounts[url] = attempt
                self.update(url) {
                    $0.state = .downloading
                    $0.errorMessage = "网络中断，正在自动重试（第 \(attempt) 次），已下载部分会保留"
                }
                let delay = UInt64(attempt * 2) * 1_000_000_000
                self.retryTasks[url] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: delay)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, let current = self.record(forUrl: url),
                              current.state == .downloading else { return }
                        self.startTask(for: current)
                    }
                }
                _ = record
                return
            }
            self.retryCounts[url] = nil
            self.update(url) {
                $0.state = .failed
                $0.errorMessage = Network.chineseMessage(for: error) + "，点继续可断点续传"
            }
        }
    }
}
