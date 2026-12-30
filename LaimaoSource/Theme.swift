import SwiftUI
import ImageIO
import UIKit

/// 深蓝 #1B2F5D 主色、浅色卡片、跟随系统深浅色（界面以预览图为准）。
extension Color {
    static let brand = Color(red: 0x1B / 255.0, green: 0x2F / 255.0, blue: 0x5D / 255.0)
    static let cardBackground = Color(.secondarySystemGroupedBackground)
    static let pageBackground = Color(.systemGroupedBackground)
}

enum Format {
    static func size(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        // 十进制口径；10 MB 以下保留两位小数，避免 1.25 MB 被四舍五入成 1.3 MB
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000.0) }
        if mb >= 10 { return String(format: "%.1f MB", mb) }
        if mb >= 1 { return String(format: "%.2f MB", mb) }
        return String(format: "%.0f KB", Double(bytes) / 1000.0)
    }

    // DateFormatter 创建很贵，列表每行每帧都建会卡；全局复用两个
    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日"; return f
    }()
    private static let fullFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy年M月d日"; return f
    }()

    static func date(_ date: Date?) -> String? {
        guard let date else { return nil }
        return shortFormatter.string(from: date)
    }

    static func fullDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        return fullFormatter.string(from: date)
    }

    static func stars(_ stars: Int?) -> String? {
        guard let stars, stars > 0 else { return nil }
        if stars >= 10000 { return String(format: "★ %.1f万", Double(stars) / 10000.0) }
        if stars >= 1000 { return String(format: "★ %.1fk", Double(stars) / 1000.0) }
        return "★ \(stars)"
    }
}


/// 图标缓存：内存 NSCache + 磁盘缓存 + ImageIO 降采样。
/// 1.0.3 深挖卡顿：旧实现是 actor，下载/读盘/解码全串行排队，
/// 一屏图标逐个等；失败图标无负缓存、每行出现都重试打网络（请求风暴）。
/// 现在：内存命中同步直出（不闪占位），下载解码并行但限并发 6，
/// 失败记负缓存 10 分钟不再重试。
final class IconCache: @unchecked Sendable {
    static let shared = IconCache()
    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var failures: [String: Date] = [:]
    private let gate = DispatchSemaphore(value: 6)

    init() {
        memory.countLimit = 400
        memory.totalCostLimit = 48 * 1024 * 1024
    }

    private var diskDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func diskURL(for key: String) -> URL {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = hash &* 33 &+ UInt64(byte) }
        return diskDir.appendingPathComponent(String(hash, radix: 16) + ".img")
    }

    /// 同步查内存：列表行首帧就能出图，不先闪字母牌再跳
    func peek(urlString: String?) -> UIImage? {
        guard let urlString else { return nil }
        return memory.object(forKey: urlString as NSString)
    }

    func image(url: URL, maxPixel: CGFloat) async -> UIImage? {
        let key = url.absoluteString
        if let hit = memory.object(forKey: key as NSString) { return hit }
        lock.lock()
        if let failedAt = failures[key], Date().timeIntervalSince(failedAt) < 600 {
            lock.unlock()
            return nil
        }
        if let task = inFlight[key] {
            lock.unlock()
            return await task.value
        }
        let task = Task.detached(priority: .utility) { [self] () -> UIImage? in
            gate.wait()
            defer { gate.signal() }
            let file = diskURL(for: key)
            var data = try? Data(contentsOf: file)
            if data == nil {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                request.cachePolicy = .returnCacheDataElseLoad
                data = try? await URLSession.shared.data(for: request).0
                if let data, data.count > 100 {
                    try? data.write(to: file, options: [.atomic])
                }
            }
            guard let data, data.count > 100 else { return nil }
            return Self.downsample(data: data, maxPixel: maxPixel)
        }
        inFlight[key] = task
        lock.unlock()
        let image = await task.value
        lock.lock()
        inFlight[key] = nil
        if image == nil { failures[key] = Date() }
        lock.unlock()
        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            memory.setObject(image, forKey: key as NSString, cost: cost)
        }
        return image
    }

    /// 只解码到显示尺寸（@3x），不把 1024 原图整张塞进内存
    private static func downsample(data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, Int(maxPixel)),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }
}

/// 应用图标：缓存远程图（降采样）+ 首字占位，圆角方形。
struct AppIconView: View {
    var urlString: String?
    var name: String
    var size: CGFloat = 52

    @State private var image: UIImage?

    init(urlString: String?, name: String, size: CGFloat = 52) {
        self.urlString = urlString
        self.name = name
        self.size = size
        _image = State(initialValue: IconCache.shared.peek(urlString: urlString))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .task(id: urlString) {
            guard let urlString, let url = URL(string: urlString) else { return }
            image = await IconCache.shared.image(url: url, maxPixel: size * 3)
        }
    }

    private var placeholder: some View {
        ZStack {
            Color.brand
            Text(String(name.prefix(1)))
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
    }
}

/// 来源小标签（赖猫目录 / Polaris 目录 / 源名）
struct OriginTag: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.medium)
            .foregroundColor(.brand)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.brand.opacity(0.12))
            .clipShape(Capsule())
    }
}

/// 应用列表行（发现/搜索/收藏/源详情共用）
struct AppRow: View {
    var app: CatalogApp
    var trailingText: String? = nil
    var trailingFilled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(urlString: app.iconUrl, name: app.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.body)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    OriginTag(text: app.originLabel)
                }
                if let summary = app.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Text(metaLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let trailingText {
                Text(trailingText)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(trailingFilled ? .white : .brand)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(trailingFilled ? Color.brand : Color.brand.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .padding(14)
        .frame(minHeight: 80)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var metaLine: String {
        var parts: [String] = []
        if let version = app.version { parts.append(version) }
        if let size = Format.size(app.sizeBytes) { parts.append(size) }
        if let minOS = app.minOS { parts.append("iOS \(minOS)+") }
        if let stars = Format.stars(app.stars) { parts.append(stars) }
        if let date = Format.date(app.updatedAt) { parts.append(date) }
        return parts.joined(separator: "  ")
    }
}

/// 分区标题
struct SectionHeader: View {
    var title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3)
                .fontWeight(.bold)
            Spacer()
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

/// 空状态
struct EmptyHint: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
    }
}

/// 分类筛选条（全部/游戏/影音/工具/社交/阅读/签名与容器/其他），发现/搜索/源详情共用
struct CategoryFilterBar: View {
    @Binding var selection: CategoryFilter
    /// 各分类条数（可选，传了就显示在标签后）
    var counts: [CategoryFilter: Int]? = nil

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CategoryFilter.allCases) { filter in
                    Button {
                        selection = filter
                    } label: {
                        Text(label(for: filter))
                            .font(.subheadline)
                            .fontWeight(selection == filter ? .semibold : .regular)
                            .foregroundColor(selection == filter ? .white : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(selection == filter ? Color.brand : Color.cardBackground)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func label(for filter: CategoryFilter) -> String {
        guard let counts, let count = counts[filter] else { return filter.rawValue }
        return "\(filter.rawValue) \(count)"
    }
}

/// 下载记录行：进度百分比/速度/暂停继续取消；完成后分享转签、删除
struct DownloadRow: View {
    @EnvironmentObject private var downloads: DownloadManager
    var record: DownloadRecord
    /// 完成后「分享给签名器」动作（分享本机 IPA 文件），由调用方传入
    var onTransfer: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AppIconView(urlString: record.iconUrl, name: record.name, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundColor(record.state == .failed ? .red : .secondary)
                        .lineLimit(2)
                }
                Spacer()
                Text(record.state.label)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.brand)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.brand.opacity(0.12))
                    .clipShape(Capsule())
            }
            if record.state == .downloading || record.state == .paused {
                ProgressView(value: record.progress)
                    .tint(.brand)
            }
            HStack(spacing: 14) {
                switch record.state {
                case .downloading:
                    Button("暂停") { downloads.pause(record) }
                    Button("取消", role: .destructive) { downloads.remove(record) }
                case .paused, .failed:
                    Button("继续下载") { downloads.resume(record) }
                        .fontWeight(.semibold)
                    Button("删除", role: .destructive) { downloads.remove(record) }
                case .completed:
                    if let onTransfer {
                        Button("分享给签名器") { onTransfer() }
                            .fontWeight(.semibold)
                    }
                    ShareLink(item: downloads.fileURL(for: record)) {
                        Text("分享到签名器")
                    }
                    Button("删除", role: .destructive) { downloads.remove(record) }
                }
                Spacer()
            }
            .font(.subheadline)
            .foregroundColor(.brand)
        }
        .padding(14)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var statusLine: String {
        switch record.state {
        case .downloading:
            let percent = Int(record.progress * 100)
            let done = Format.size(record.bytesWritten) ?? "0 KB"
            let total = Format.size(record.totalBytes) ?? "未知大小"
            let speed = downloads.speeds[record.url].flatMap { Format.size(Int64($0)) }
            return "\(percent)% · \(done) / \(total)" + (speed.map { " · \($0)/s" } ?? "")
        case .paused:
            let percent = Int(record.progress * 100)
            return "已下 \(percent)% · \(Format.size(record.bytesWritten) ?? "0 KB")，继续可断点续传"
        case .completed:
            return [record.version, Format.size(record.totalBytes)].compactMap { $0 }.joined(separator: " · ")
        case .failed:
            return record.errorMessage ?? "下载失败"
        }
    }
}
