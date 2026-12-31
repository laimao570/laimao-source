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




/// 通透玻璃的环境背景（1.1.0 光晕加浓）：玻璃要通透，背后必须有颜色可透。
/// 旧版纯灰底 + 白色高光层 = 奶白实心（洋洋哥哥真机反馈）。
/// 现在页面底是柔和彩色光晕（深蓝/青/紫，浅深色都克制），
/// 卡片/胶囊/悬浮栏的清澈玻璃把光晕透出来，边缘高光折射。
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            LinearGradient(colors: scheme == .dark ? [Color(red:0.05,green:0.09,blue:0.20), Color(red:0.10,green:0.06,blue:0.22)] : [Color(red:0.82,green:0.89,blue:1.0), Color(red:0.92,green:0.86,blue:1.0)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(red:0.10,green:0.38,blue:1.0).opacity(scheme == .dark ? 0.55 : 0.58), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color(red:0.0,green:0.85,blue:0.78).opacity(scheme == .dark ? 0.45 : 0.48), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 460)
            RadialGradient(colors: [Color(red:0.58,green:0.28,blue:1.0).opacity(scheme == .dark ? 0.48 : 0.45), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: 560)
            RadialGradient(colors: [Color(red:1.0,green:0.50,blue:0.28).opacity(scheme == .dark ? 0.34 : 0.36), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

extension View {
    func ambientPageBackground() -> some View {
        background(AmbientBackground())
    }

    /// SF Symbol 替换过渡：symbolEffect 是 iOS 17+ API，部署目标 iOS 16，
    /// 必须 #available 守卫；iOS 16 直接切换图标，不报错。
    @ViewBuilder
    func symbolReplaceTransition() -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }
}

/// 全局液态玻璃（1.1.0 极清澈：原生 Glass.clear，降级去磨砂近乎透明）
/// 全局液态玻璃（洋洋哥哥 1.0.6 定）：iOS 26 走原生 glassEffect，
/// 旧系统降级 regularMaterial + 细描边（明说降级，不冒充原生）。
/// 性能护栏：列表行只用 regular 非交互玻璃、无阴影无模糊叠加，
/// 交互玻璃只给按钮/胶囊；底栏是系统 TabView，iOS 26 自动液态玻璃。
extension View {
    // 编译期守卫：Glass/glassEffect 是 iOS 26 SDK（Xcode 26 / Swift 6.2）才有的符号，
    // #available 只是运行时判断，旧 SDK 编译期照样报 cannot find 'Glass' in scope。
    // CI 现为 macos-15 + Xcode 16.4，走 material 降级先编过；
    // workflow 换到带 Xcode 26 的镜像后同一份代码自动启用原生液态玻璃，无需再改。
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 按 Apple 官方示例链式直传，不用变量赋值：
            // var glass = Glass.clear; glass = glass.tint(tint) 在 Xcode 26
            // 报 type '()' cannot conform to 'GlassEffect'（1.1.0 新机器实测）。
            switch (tint, interactive) {
            case let (.some(tint), true):
                self.glassEffect(.clear.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
            case let (.some(tint), false):
                self.glassEffect(.clear.tint(tint), in: .rect(cornerRadius: cornerRadius))
            case (.none, true):
                self.glassEffect(.clear.interactive(), in: .rect(cornerRadius: cornerRadius))
            case (.none, false):
                self.glassEffect(.clear, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            materialSurface(cornerRadius: cornerRadius, tint: tint)
        }
        #else
        materialSurface(cornerRadius: cornerRadius, tint: tint)
        #endif
    }

    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            switch (tint, interactive) {
            case let (.some(tint), true):
                self.glassEffect(.clear.tint(tint).interactive(), in: .capsule)
            case let (.some(tint), false):
                self.glassEffect(.clear.tint(tint), in: .capsule)
            case (.none, true):
                self.glassEffect(.clear.interactive(), in: .capsule)
            case (.none, false):
                self.glassEffect(.clear, in: .capsule)
            }
        } else {
            materialCapsule(tint: tint)
        }
        #else
        materialCapsule(tint: tint)
        #endif
    }

    // 1.0.7 玻璃加强（洋洋哥哥：一点玻璃效果都没看到）：旧 SDK 也要看得见——
    // ultraThinMaterial 让背景内容透出 + 白色渐变高光层 + 渐变描边（上亮下暗）。
    // 列表行仍无阴影（滑动性能），阴影只给悬浮底栏（floatingGlassCapsule）。
    private func materialSurface(cornerRadius: CGFloat, tint: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self.background(
            ZStack {
                // 1.1.0 极清澈：去掉 ultraThinMaterial——浅色下它本身就是奶白磨砂，
                // 是 1.0.9 真机不通透的根源。改近乎透明填充，背景光晕强透出，
                // 只靠边缘高光 + 顶部反光勾出玻璃；文字靠深色字 + 光晕克制保可读。
                shape.fill(Color(.systemBackground).opacity(0.10))
                shape.fill(LinearGradient(
                    colors: [Color.white.opacity(0.20), Color.white.opacity(0.0)],
                    startPoint: .top, endPoint: .center))
                if let tint { shape.fill(tint.opacity(0.08)) }
            }
        )
        .overlay(shape.strokeBorder(glassEdge, lineWidth: 1.2))
    }

    private func materialCapsule(tint: Color?) -> some View {
        self.background(
            ZStack {
                Capsule().fill(Color(.systemBackground).opacity(0.12))
                Capsule().fill(LinearGradient(
                    colors: [Color.white.opacity(0.22), Color.white.opacity(0.0)],
                    startPoint: .top, endPoint: .center))
                // 选中态品牌色玻璃：清澈但白字要读得清，0.52 保底
                if let tint { Capsule().fill(tint.opacity(0.52)) }
            }
        )
        .overlay(Capsule().strokeBorder(glassEdge, lineWidth: 1.2))
    }

    /// 玻璃边缘高光：顶部近白、底部带一点环境色，描边 1pt 看得见
    private var glassEdge: LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(1.0), Color.white.opacity(0.45), Color.primary.opacity(0.28)],
            startPoint: .top, endPoint: .bottom)
    }

    /// 悬浮功能区专用：清澈玻璃胶囊 + 柔和阴影浮在内容之上（全屏只此一处阴影）
    func floatingGlassCapsule() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return AnyView(self.glassEffect(.clear.interactive(), in: .capsule)
                .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8))
        }
        #endif
        return AnyView(self
            .background(
                ZStack {
                    // 悬浮栏同样去磨砂：内容从胶囊下清晰透出才是通透，
                    // 填充略高于卡片保标签可读
                    Capsule().fill(Color(.systemBackground).opacity(0.24))
                    Capsule().fill(LinearGradient(
                        colors: [Color.white.opacity(0.26), Color.white.opacity(0.02)],
                        startPoint: .top, endPoint: .center))
                }
            )
            .overlay(Capsule().strokeBorder(glassEdge, lineWidth: 1.2))
            .shadow(color: Color.black.opacity(0.20), radius: 18, y: 8))
    }
}

/// 图标缓存：内存 NSCache + 磁盘缓存 + ImageIO 降采样。
/// 1.0.4 深挖卡顿：1.0.3 的下载任务是 Task.detached + 信号量，
/// 行滑出屏幕任务也不取消，快速下滑时成百上千个已滑过的图标
/// 还在排队下载解码抢 CPU/网络，越滑越卡。现在：
/// - 结构化任务随行消失自动取消，排队中的直接放弃；
/// - 可取消的异步限流门（并发 6），不占线程等信号量；
/// - 磁盘目录只建一次（旧版每张图标都 createDirectory）；
/// - 专用会话限每主机连接，失败负缓存 10 分钟不变。
final class IconCache: @unchecked Sendable {
    static let shared = IconCache()
    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var failures: [String: Date] = [:]
    private let gate = AsyncGate(permits: 8)
    private let session: URLSession
    private let diskDir: URL

    init() {
        memory.countLimit = 600
        memory.totalCostLimit = 48 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        diskDir = base.appendingPathComponent("Icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    private func diskURL(for key: String) -> URL {
        var hash: UInt64 = 5381
        for byte in key.utf8 { hash = hash &* 33 &+ UInt64(byte) }
        return diskDir.appendingPathComponent(String(hash, radix: 16) + ".img")
    }

    /// 解析规则升级时清负缓存：旧解析失败的结果别钉死 10 分钟
    func clearFailures() {
        lock.lock(); failures.removeAll(); lock.unlock()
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
        if let failedAt = failures[key], Date().timeIntervalSince(failedAt) < 60 {
            lock.unlock()
            return nil
        }
        if let task = inFlight[key] {
            lock.unlock()
            return await task.value
        }
        // 不用 detached：调用方（列表行）消失/取消时这里跟着取消，
        // 滑过去的图标不再下载解码
        let task = Task(priority: .utility) { [self] () -> UIImage? in
            guard await gate.acquire() else { return nil }
            defer { Task { await gate.release() } }
            if Task.isCancelled { return nil }
            let file = diskURL(for: key)
            var data = try? Data(contentsOf: file)
            if data == nil {
                if Task.isCancelled { return nil }
                // 失败重试一次 + 校验状态码：404 错误页不能当图标缓存，
                // 一次网络抖动也不能让封面钉死成字母牌
                for attempt in 0..<2 where data == nil {
                    if attempt > 0 { try? await Task.sleep(nanoseconds: 600_000_000) }
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 12
                    if let (d, resp) = try? await session.data(for: request),
                       (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true {
                        data = d
                    }
                }
                // http 图标先试 https（多数主机支持），不行再靠 ATS 例外走原 http
                if data == nil, url.scheme == "http",
                   var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    comps.scheme = "https"
                    if let httpsURL = comps.url {
                        var retry = URLRequest(url: httpsURL)
                        retry.timeoutInterval = 12
                        data = try? await session.data(for: retry).0
                    }
                }
                if let data, data.count > 100 {
                    let toWrite = data
                    Task.detached(priority: .background) {
                        try? toWrite.write(to: file, options: [.atomic])
                    }
                }
            }
            guard let data, data.count > 100, !Task.isCancelled else { return nil }
            let image = Self.downsample(data: data, maxPixel: maxPixel)
            if image == nil {
                // 磁盘里存了坏数据（错误页等）会永远解码失败：删掉下次重拉
                try? FileManager.default.removeItem(at: file)
            }
            return image
        }
        inFlight[key] = task
        lock.unlock()
        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        lock.lock()
        inFlight[key] = nil
        // 取消不算失败，不进负缓存（滑回来还要能加载）
        if image == nil, !Task.isCancelled { failures[key] = Date() }
        lock.unlock()
        if let image {
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            memory.setObject(image, forKey: key as NSString, cost: Int(pixels * 4))
        }
        return image
    }

    /// 只解码到显示尺寸，不把 1024 原图整张塞进内存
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

/// 可取消的异步限流门：排队等许可时任务被取消就直接放弃，
/// 不像信号量那样占着线程、滑过去的活还排队干完。
actor AsyncGate {
    private var permits: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(permits: Int) { self.permits = permits }

    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if permits > 0 {
            permits -= 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    func release() {
        if waiters.isEmpty {
            permits += 1
        } else {
            let waiter = waiters.removeFirst()
            waiter.continuation.resume(returning: true)
        }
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
            guard image == nil, let urlString, let url = URL(string: urlString) else { return }
            // 快速下滑时行一闪而过：停稳 40ms 还在屏上才加载，
            // 飞过去的行不发请求、不解码
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            let loaded = await IconCache.shared.image(url: url, maxPixel: min(size * 3, 180))
            if !Task.isCancelled { image = loaded }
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
            .background(Capsule().fill(Color.brand.opacity(0.12)))
    }
}

/// 应用列表行（发现/搜索/收藏/源详情共用）
/// 简介照 LCSign 信息量：默认两行，长简介点「展开」看全文。
/// Equatable 只比展示字段：store 任何状态变化时，未变的行跳过重绘。
struct AppRow: View, Equatable {
    var app: CatalogApp
    var trailingText: String? = nil
    var trailingFilled: Bool = false
    @State private var expanded = false

    static func == (lhs: AppRow, rhs: AppRow) -> Bool {
        lhs.app.id == rhs.app.id
            && lhs.app.name == rhs.app.name
            && lhs.app.iconUrl == rhs.app.iconUrl
            && lhs.app.introText == rhs.app.introText
            && lhs.app.version == rhs.app.version
            && lhs.app.sizeBytes == rhs.app.sizeBytes
            && lhs.app.originLabel == rhs.app.originLabel
            && lhs.app.stars == rhs.app.stars
            && lhs.app.updatedAt == rhs.app.updatedAt
            && lhs.trailingText == rhs.trailingText
            && lhs.trailingFilled == rhs.trailingFilled
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AppIconView(urlString: app.iconUrl, name: app.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.body)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    OriginTag(text: app.originLabel)
                }
                if let intro = app.introText, !intro.isEmpty {
                    Text(intro)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    if isLongIntro(intro) {
                        Text(expanded ? "收起 ⌃" : "展开 ⌄")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.brand)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture { expanded.toggle() }
                    }
                }
                HStack(spacing: 8) {
                    if let stars = Format.stars(app.stars) {
                        Text(stars)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.brand)
                            .fixedSize()
                            .layoutPriority(1)
                    }
                    Text(metaLine)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if let trailingText {
                Text(trailingText)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.white) // 深蓝玻璃底统一白字，trailingFilled 不再区分字色
                    .lineLimit(1)
                    .frame(width: 72, height: 36)
                    .glassCapsule(tint: .brand)
            }
        }
        .padding(14)
        .frame(minHeight: 80)
        .glassSurface(cornerRadius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func isLongIntro(_ intro: String) -> Bool {
        intro.count > 56 || intro.contains("\n")
    }

    private var metaLine: String {
        var parts: [String] = []
        if let version = app.version { parts.append(version) }
        if let size = Format.size(app.sizeBytes) { parts.append(size) }
        if let minOS = app.minOS { parts.append("iOS \(minOS)+") }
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
                            .lineLimit(1)
                            .frame(height: 38)
                            .padding(.horizontal, 14)
                            .glassCapsule(tint: selection == filter ? .brand : nil)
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
        .glassSurface(cornerRadius: 18)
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
