import Foundation

/// 全局状态：双目录、软件源订阅、收藏追更、设置。
/// 数据只存本机（Application Support JSON + UserDefaults），拉取失败保留缓存不白屏。
@MainActor
final class AppStore: ObservableObject {
    @Published var laimaoApps: [CatalogApp] = []
    @Published var polarisApps: [CatalogApp] = []
    @Published var sources: [SourceSubscription] = []
    @Published var favorites: [Favorite] = []
    /// 手动录入的单个软件（本机保存，发现/搜索可见，可导出源条目）
    @Published var manualApps: [CatalogApp] = []
    @Published var isRefreshing = false
    /// 检测到的本 App 新版条目（源里自己的条目），有值时根视图弹窗
    @Published var availableUpdate: CatalogApp?
    @Published var isCheckingUpdate = false
    /// 设置页正在展示更新详情时，根视图弹窗让位，避免双弹
    @Published var updatePresentedInSettings = false
    /// 1.1.4 更新公告：升级到新版首次打开弹窗，关闭后本版不再弹
    @Published var showAnnouncement = false
    @Published var announcementMuted: Bool {
        didSet { defaults.set(announcementMuted, forKey: Keys.announcementMuted) }
    }
    @Published var lastRefreshAt: Date?
    @Published var statusMessage: String?
    /// 推入详情页时 +1，悬浮底栏据此隐藏（自定义栏不会像系统栏自动让位）
    @Published var floatingBarHiddenCount = 0
    // 派生列表缓存：数据变化时重算一次，渲染时不再每帧合并去重排序
    @Published private(set) var featuredApps: [CatalogApp] = []
    @Published private(set) var radarApps: [CatalogApp] = []
    @Published private(set) var allLocalApps: [CatalogApp] = []
    @Published private(set) var enabledSourceApps: [CatalogApp] = []
    /// 发现页「我的软件源」聚合段：已启用导入源（不含预置源）的应用，
    /// 已与精选/雷达去重（目录优先），段内再按条目去重。
    @Published private(set) var importedApps: [CatalogApp] = []
    /// 已启用导入源的名称（聚合段副标题用）
    @Published private(set) var importedSourceNames: [String] = []
    /// 双目录合并缓存（搜索用，不再每帧现算）
    @Published private(set) var mergedCatalogCache: [CatalogApp] = []
    /// 去重键 → 最新条目索引：详情页查最新版 O(1)，
    /// 旧版每次渲染全表扫两万条建 Set，是详情/滑动卡顿源头之一
    private var latestIndex: [String: CatalogApp] = [:]
    private var derivedToken = 0
    private var persistTasks: [String: Task<Void, Never>] = [:]

    // 设置（UserDefaults；Token 只存本机、不进导出）
    @Published var defaultSignerId: String {
        didSet { defaults.set(defaultSignerId, forKey: Keys.defaultSigner) }
    }
    @Published var customSignerName: String {
        didSet { defaults.set(customSignerName, forKey: Keys.customSignerName) }
    }
    @Published var customSignerTemplate: String {
        didSet { defaults.set(customSignerTemplate, forKey: Keys.customSignerTemplate) }
    }
    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }
    @Published var splashEnabled: Bool {
        didSet { defaults.set(splashEnabled, forKey: Keys.splash) }
    }
    /// 转签分享完成后自动删除本地 IPA（默认开，不长期占手机空间）
    @Published var deleteAfterTransfer: Bool {
        didSet { defaults.set(deleteAfterTransfer, forKey: Keys.deleteAfterTransfer) }
    }
    /// 直链转签线路：mirror=加速镜像（失效自动回退原链）/ original=GitHub 原链
    @Published var directLinkRoute: String {
        didSet { defaults.set(directLinkRoute, forKey: Keys.directLinkRoute) }
    }
    @Published var githubToken: String {
        didSet { defaults.set(githubToken, forKey: Keys.githubToken) }
    }
    /// 软件源排序方式：manual=手动顺序 / name / count / recent，持久化
    @Published var sourceSortMode: String {
        didSet { defaults.set(sourceSortMode, forKey: Keys.sourceSortMode) }
    }
    /// GitHub 配额（填 Token 后校验显示，旧版填了没任何反应）
    @Published var tokenQuota: String?
    @Published var tokenChecking = false

    private let defaults = UserDefaults.standard
    private var catalogEtags: [String: String] = [:]
    private var refreshTask: Task<Void, Never>?
    private var refreshToken = 0
    private var updateTask: Task<Void, Never>?
    private var updateDismissedThisLaunch = false
    private var updateCheckedThisLaunch = false

    private enum Keys {
        static let defaultSigner = "defaultSignerId"
        static let customSignerName = "customSignerName"
        static let customSignerTemplate = "customSignerTemplate"
        static let appearance = "appearance"
        static let splash = "splashEnabled"
        static let deleteAfterTransfer = "deleteAfterTransfer"
        static let directLinkRoute = "directLinkRoute"
        static let githubToken = "githubToken"
        static let sourceSortMode = "sourceSortMode"
        static let catalogEtags = "catalogEtags"
        /// 用户点「忽略此版」记住的版本号：该版不再自动弹窗，更高版本仍提醒
        static let ignoredUpdateVersion = "ignoredUpdateVersion"
        static let lastSeenVersion = "lastSeenVersion"
        static let announcementMuted = "announcementMuted"
    }

    init() {
        defaultSignerId = defaults.string(forKey: Keys.defaultSigner) ?? "lcsign"
        customSignerName = defaults.string(forKey: Keys.customSignerName) ?? ""
        customSignerTemplate = defaults.string(forKey: Keys.customSignerTemplate) ?? ""
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        splashEnabled = defaults.object(forKey: Keys.splash) as? Bool ?? true
        deleteAfterTransfer = defaults.object(forKey: Keys.deleteAfterTransfer) as? Bool ?? true
        directLinkRoute = defaults.string(forKey: Keys.directLinkRoute) ?? "mirror"
        githubToken = defaults.string(forKey: Keys.githubToken) ?? ""
        sourceSortMode = defaults.string(forKey: Keys.sourceSortMode) ?? "manual"
        catalogEtags = defaults.dictionary(forKey: Keys.catalogEtags) as? [String: String] ?? [:]
        announcementMuted = defaults.bool(forKey: Keys.announcementMuted)
        loadPersisted()
        // 1.1.3：内置三源（赖猫/SUASM/N1）放设置里开关，默认全关；
        // 首次升级先移除这三条，设置里打开才订阅显示
        if !defaults.bool(forKey: "presetSourcesInSettingsV113") {
            let presetURLs = Set(Self.presetSources().map(\.url))
            sources.removeAll { presetURLs.contains($0.url) }
            defaults.set(true, forKey: "presetSourcesInSettingsV113")
            persistSources()
        }
        recomputeDerived()
    }

    static func presetSources() -> [SourceSubscription] {
        [presetSource(),
         SourceSubscription(name: "SUASM", url: "https://suasm.com/appstore", iconUrl: nil,
                            enabled: true, isPreset: true, health: .unknown, latencyMs: nil,
                            lastCheckedAt: nil, lastError: nil, etag: nil, apps: []),
         SourceSubscription(name: "N1", url: "https://n1.17717.top/cracked_source.json", iconUrl: nil,
                            enabled: true, isPreset: true, health: .unknown, latencyMs: nil,
                            lastCheckedAt: nil, lastError: nil, etag: nil, apps: [])]
    }

    static func presetSource() -> SourceSubscription {
        SourceSubscription(
            name: AppConfig.appName,
            url: AppConfig.presetSourceURL.absoluteString,
            iconUrl: AppConfig.coverURL.absoluteString,
            enabled: true,
            isPreset: true,
            health: .unknown,
            latencyMs: nil,
            lastCheckedAt: nil,
            lastError: nil,
            etag: nil,
            apps: []
        )
    }

    // MARK: - 派生数据

    /// 双目录合并去重缓存（recomputeDerived 后台算好）
    var mergedCatalogApps: [CatalogApp] { mergedCatalogCache }

    struct Derived {
        var featured: [CatalogApp]
        var radar: [CatalogApp]
        var merged: [CatalogApp]
        var enabledSourceApps: [CatalogApp]
        var allLocal: [CatalogApp]
        var imported: [CatalogApp]
        var importedNames: [String]
        var latestIndex: [String: CatalogApp]
    }

    /// 派生列表纯计算（后台线程跑）：两万级大源去重/建索引不在主线程做，
    /// 旧版在主线程多趟扫全表，刷新/导入后滑动明显卡。
    nonisolated static func computeDerived(
        sources: [SourceSubscription], laimao: [CatalogApp], polaris: [CatalogApp], manual: [CatalogApp] = []
    ) -> Derived {
        var seen = Set<String>()
        var merged: [CatalogApp] = []
        for app in manual + laimao + polaris {
            if app.dedupKeys.contains(where: { seen.contains($0) }) { continue }
            seen.formUnion(app.dedupKeys)
            merged.append(app)
        }
        let enabled = sources.filter { $0.enabled }.flatMap { $0.apps }
        let featured: [CatalogApp]
        if let preset = sources.first(where: { $0.url == AppConfig.presetSourceURL.absoluteString }), !preset.apps.isEmpty {
            featured = preset.apps
        } else {
            featured = laimao
        }
        let featuredKeys = Set(featured.flatMap { $0.dedupKeys })
        let radar = merged.filter { app in
            !app.dedupKeys.contains(where: { featuredKeys.contains($0) })
        }
        var seenAll = Set<String>()
        var allLocal: [CatalogApp] = []
        allLocal.reserveCapacity(merged.count + enabled.count)
        for app in merged + enabled {
            if app.dedupKeys.contains(where: { seenAll.contains($0) }) { continue }
            seenAll.formUnion(app.dedupKeys)
            allLocal.append(app)
        }
        let importedSources = sources.filter { $0.enabled && $0.url != AppConfig.presetSourceURL.absoluteString } // SUASM/N1 预置也进我的软件源段
        var importedSeen = featuredKeys
        importedSeen.formUnion(radar.flatMap { $0.dedupKeys })
        var imported: [CatalogApp] = []
        imported.reserveCapacity(importedSources.reduce(0) { $0 + $1.apps.count })
        for source in importedSources {
            for app in source.apps {
                if app.dedupKeys.contains(where: { importedSeen.contains($0) }) { continue }
                importedSeen.formUnion(app.dedupKeys)
                imported.append(app)
            }
        }
        var index: [String: CatalogApp] = [:]
        index.reserveCapacity(allLocal.count * 2)
        for app in allLocal {
            for key in app.dedupKeys {
                if let existing = index[key] {
                    if compareVersions(app.version ?? "0", existing.version ?? "0") == .orderedDescending {
                        index[key] = app
                    }
                } else {
                    index[key] = app
                }
            }
        }
        return Derived(
            featured: featured, radar: radar, merged: merged,
            enabledSourceApps: enabled, allLocal: allLocal,
            imported: imported, importedNames: importedSources.map { $0.name },
            latestIndex: index
        )
    }

    /// 数据变化后重算派生列表：后台算、主线程只赋值（防旧结果覆盖新数据）
    func recomputeDerived() {
        derivedToken += 1
        let token = derivedToken
        let snapshotSources = sources
        let snapshotLaimao = laimaoApps
        let snapshotPolaris = polarisApps
        let snapshotManual = manualApps
        Task.detached(priority: .userInitiated) { [weak self] in
            let derived = Self.computeDerived(
                sources: snapshotSources, laimao: snapshotLaimao, polaris: snapshotPolaris, manual: snapshotManual)
            await MainActor.run { [weak self] in
                guard let self, self.derivedToken == token else { return }
                self.featuredApps = derived.featured
                self.radarApps = derived.radar
                self.mergedCatalogCache = derived.merged
                self.enabledSourceApps = derived.enabledSourceApps
                self.allLocalApps = derived.allLocal
                self.importedApps = derived.imported
                self.importedSourceNames = derived.importedNames
                self.latestIndex = derived.latestIndex
            }
        }
    }

    func sorted(_ apps: [CatalogApp], by mode: SortMode) -> [CatalogApp] {
        Self.sortedApps(apps, by: mode)
    }

    /// 来源优先级：赖猫目录在前、Polaris 目录在后。
    /// Polaris 条目自带 featured=true，旧版综合推荐先比 featured，
    /// 导致 i短剧/OneApp/Getipa 三条 Polaris 压过赖猫目录高星条目排最上面。
    nonisolated static func originRank(_ origin: CatalogOrigin) -> Int {
        switch origin {
        case .manual: return 0   // 手动录入（自己的）
        case .laimao: return 1   // 赖猫目录
        case .source: return 2   // 订阅的软件源
        case .github: return 3
        case .polaris: return 4  // Polaris 目录最后
        }
    }

    /// 排序规则（洋洋哥哥 2026-12-31 严格执行）：
    /// 综合推荐=随机洗牌（seed 每次刷新变）；最近更新=纯按更新时间；
    /// 最多星标=按 GitHub/Gitee 实际星标真实排序，没星标的不进
    /// （自己上传的软件源条目/手动录入不进星标排序）。
    /// 赖猫精选段不走这里，顺序不动。
    nonisolated static func sortedApps(_ apps: [CatalogApp], by mode: SortMode, seed: UInt64 = 0) -> [CatalogApp] {
        switch mode {
        case .recommended:
            return seededShuffle(apps, seed: seed)
        case .recent:
            return apps.sorted { a, b in
                let da = a.updatedAt ?? .distantPast, db = b.updatedAt ?? .distantPast
                if da != db { return da > db }
                return a.name.localizedCompare(b.name) == .orderedAscending
            }
        case .stars:
            return apps
                .filter { app in
                    guard let stars = app.stars, stars > 0 else { return false }
                    if app.origin == .manual { return false }
                    if let repo = app.repo, repo.lowercased().hasPrefix("laimao570/") { return false }
                    return true
                }
                .sorted { a, b in
                    let sa = a.stars ?? 0, sb = b.stars ?? 0
                    if sa != sb { return sa > sb }
                    return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
                }
        }
    }

    /// 带种子的洗牌：同一次刷新内顺序稳定（滑动不跳），
    /// 下拉刷新换 seed 重新洗牌。
    nonisolated static func seededShuffle(_ apps: [CatalogApp], seed: UInt64) -> [CatalogApp] {
        var result = apps
        var state = seed &+ 0x9E3779B97F4A7C15
        func nextRandom() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        guard result.count > 1 else { return result }
        for i in stride(from: result.count - 1, through: 1, by: -1) {
            let j = Int(nextRandom() % UInt64(i + 1))
            result.swapAt(i, j)
        }
        return result
    }

    /// 最多星标：给有仓库但没星标的条目去 GitHub/Gitee 查实际星标数，
    /// 查到回填各列表并缓存 6 小时。自己上传的源条目/手动录入不查。
    func ensureRealStars() {
        let now = Date().timeIntervalSince1970
        var cache = defaults.dictionary(forKey: "starsCache") as? [String: [Double]] ?? [:]
        var wanted: [String] = []
        for app in radarApps + importedApps {
            guard let repo = app.repo, !repo.isEmpty, app.origin != .manual,
                  !repo.lowercased().hasPrefix("laimao570/") else { continue }
            if let hit = cache[repo], hit.count == 2, now - hit[1] < 6 * 3600 {
                if app.stars != Int(hit[0]) { applyStars(repo: repo, stars: Int(hit[0])) }
                continue
            }
            if !wanted.contains(repo) { wanted.append(repo) }
        }
        guard !wanted.isEmpty else { return }
        let repos = Array(wanted.prefix(200))
        let token = githubToken.isEmpty ? nil : githubToken
        Task {
            await withTaskGroup(of: (String, Int?).self) { group in
                var iterator = repos.makeIterator()
                func addNext() {
                    guard let repo = iterator.next() else { return }
                    group.addTask { (repo, await Network.fetchRepoStars(repo: repo, token: token)) }
                }
                for _ in 0..<6 { addNext() }
                for await (repo, stars) in group {
                    if let stars {
                        cache[repo] = [Double(stars), Date().timeIntervalSince1970]
                        defaults.set(cache, forKey: "starsCache")
                        applyStars(repo: repo, stars: stars)
                    }
                    addNext()
                }
            }
        }
    }

    private func applyStars(repo: String, stars: Int) {
        func patch(_ apps: inout [CatalogApp]) {
            for i in apps.indices where apps[i].repo == repo { apps[i].stars = stars }
        }
        patch(&laimaoApps); patch(&polarisApps); patch(&manualApps)
        for i in sources.indices { patch(&sources[i].apps) }
        recomputeDerived()
    }

    /// 在本地数据里找同一应用的最新条目（详情/追更用）。
    func latestEntry(for app: CatalogApp) -> CatalogApp? {
        // 索引 O(1)；索引还没建好时退回原条目，不全表扫
        for key in app.dedupKeys {
            if let hit = latestIndex[key] { return hit }
        }
        return nil
    }

    // MARK: - 刷新（双目录 + 软件源 + 追更核对）

    /// 启动时调用：刷新跑在 store 自己的任务里，开屏淡出/切页都不会取消它。
    func startInitialRefresh() {
        Task { await refreshAll() }
    }

    /// 并发调用合并到同一个刷新任务，不重复拉、也不互相取消。
    func refreshAll() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        refreshToken += 1
        let token = refreshToken
        let task = Task { await performRefresh() }
        refreshTask = task
        await task.value
        if refreshToken == token { refreshTask = nil }
    }

    /// 下拉刷新：缓存先显示，后台增量刷新，不转圈等（1.1.3）
    func startBackgroundRefresh() {
        Task { await refreshAll() }
    }

    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        var errors: [String] = []

        // 目录与各源并行拉（旧版串行，N1 大源拖住全部，下拉转圈很久）
        async let laimaoError: String? = refreshCatalogError(url: AppConfig.laimaoCatalogURL, origin: .laimao)
        async let polarisError: String? = refreshCatalogError(url: AppConfig.polarisCatalogURL, origin: .polaris)
        await withTaskGroup(of: Void.self) { group in
            for source in sources where source.enabled {
                // 没变化不重拉大源：10 分钟内成功拉过且有缓存就跳过（手动刷新源不受限）
                if !source.apps.isEmpty, source.health == .ok || source.health == .slow,
                   let checked = source.lastCheckedAt, Date().timeIntervalSince(checked) < 600 {
                    continue
                }
                group.addTask { @MainActor in await self.refreshSource(id: source.id) }
            }
        }
        if let e = await laimaoError { errors.append(e) }
        if let e = await polarisError { errors.append(e) }

        await checkFavorites()
        recomputeDerived()
        lastRefreshAt = Date()
        persistCatalogCache()
        statusMessage = errors.isEmpty ? nil : errors.joined(separator: "；")
    }

    private func refreshCatalogError(url: URL, origin: CatalogOrigin) async -> String? {
        var error: String?
        await refreshCatalog(url: url, origin: origin) { [weak self] apps in
            if origin == .laimao { self?.laimaoApps = apps } else { self?.polarisApps = apps }
        } onError: { error = "赖猫收录\($0)" }
        return error
    }

    private func refreshCatalog(
        url: URL,
        origin: CatalogOrigin,
        apply: @escaping ([CatalogApp]) -> Void,
        onError: @escaping (String) -> Void
    ) async {
        // 请求被系统中断（cancelled）自动重试两次，真失败才报中文提示
        for attempt in 0..<3 {
            do {
                let result = try await Network.fetch(url: url, etag: catalogEtags[url.absoluteString])
                if result.notModified { return }
                let data = result.data
                let apps = try await Task.detached(priority: .userInitiated) {
                    try Network.parseCatalog(data: data, origin: origin)
                }.value
                if !apps.isEmpty { apply(apps) }
                if let etag = result.etag {
                    catalogEtags[url.absoluteString] = etag
                    defaults.set(catalogEtags, forKey: Keys.catalogEtags)
                }
                return
            } catch {
                if Network.isCancellation(error), attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 600_000_000)
                    continue
                }
                onError("拉取失败：\(Network.chineseMessage(for: error))，已显示上次缓存，下拉可重试")
                return
            }
        }
    }

    func refreshSource(id: String) async {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        // 先改副本最后一次赋值：旧版逐字段改 sources[index]，
        // 每个字段都触发一次全界面重绘，刷新期间滑动必卡
        var source = sources[index]
        guard let url = URL(string: source.url) else {
            source.health = .failed
            source.lastError = "链接不合法"
            sources[index] = source
            persistSources()
            return
        }
        do {
            // 1.1.5：有解锁码的源带码拉取（header + query 双通道兼容不同源站）
            let unlockCode = UnlockKeychain.code(forSourceUrl: source.url)
            let fetchURL = (unlockCode != nil || source.showUnlock)
                ? Network.urlWithUnlock(url, code: unlockCode, udid: DeviceUDID.current())
                : url
            var headers: [String: String] = [:]
            if let unlockCode { headers["X-Unlock-Code"] = unlockCode }
            let udid = DeviceUDID.current()
            if !udid.isEmpty { headers["X-UDID"] = udid }
            // 1.1.3：大源超时放宽 60 秒；超时/断网自动重试一次；缓存先显示不清空
            var result: FetchResult
            do {
                result = try await Network.fetch(url: fetchURL, etag: source.etag, timeout: 60, headers: headers)
            } catch let e as URLError where e.code == .timedOut || e.code == .networkConnectionLost {
                result = try await Network.fetch(url: fetchURL, etag: source.etag, timeout: 60, headers: headers)
            }
            source.lastCheckedAt = Date()
            source.latencyMs = result.latencyMs
            if result.notModified {
                source.health = result.latencyMs > 3000 ? .slow : .ok
                source.lastError = nil
            } else {
                let data = result.data
                let sourceUrl = source.url
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try Network.parseSource(data: data, sourceUrl: sourceUrl)
                }.value
                if let name = parsed.name, !name.isEmpty { source.name = name }
                if let icon = parsed.iconUrl { source.iconUrl = icon }
                source.unlockURL = parsed.unlockURL ?? source.unlockURL
                source.payURL = parsed.payURL ?? source.payURL
                source.unlockKey = parsed.unlockKey ?? source.unlockKey
                source.needsUnlock = parsed.needsUnlock
                let sourceName = source.name
                source.apps = parsed.apps.map { app in
                    var copy = app
                    if copy.sourceName == nil { copy.sourceName = sourceName }
                    return copy
                }
                source.etag = result.etag
                source.health = result.latencyMs > 3000 ? .slow : .ok
                source.lastError = nil
            }
        } catch {
            // 失败保留上次缓存，只标健康状态
            source.health = .failed
            source.lastCheckedAt = Date()
            source.lastError = Network.chineseMessage(for: error)
        }
        // 刷新期间源可能被删/下标变化，按 id 找回来再赋值
        if let current = sources.firstIndex(where: { $0.id == id }) {
            sources[current] = source
        }
        recomputeDerived()
        persistSources()
        // 有解锁码但还没兑换成功：自动兑换一次（成功后重拉拿解锁版列表）
        if source.showUnlock, source.isUnlocked != true,
           UnlockKeychain.code(forSourceUrl: source.url) != nil, source.unlockURL != nil {
            _ = await redeemSource(id: id, refetch: true)
        }
    }

    /// 兑换解锁：把本机存的解锁码 + UDID 发给源站授权接口，成功标记已解锁。
    /// 返回 nil 成功，否则中文错误。refetch=true 时成功后重拉源列表。
    @discardableResult
    func redeemSource(id: String, refetch: Bool) async -> String? {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return "源不存在" }
        var source = sources[index]
        guard let code = UnlockKeychain.code(forSourceUrl: source.url), !code.isEmpty else {
            return "还没填解锁码"
        }
        guard let unlockURL = source.unlockURL, !unlockURL.isEmpty else {
            // 源站没给授权接口：码已随拉取带上（query/header），按已填码处理
            source.isUnlocked = true
            source.unlockedAt = Date()
            sources[index] = source
            persistSources()
            if refetch { await refreshSource(id: id) }
            return nil
        }
        do {
            let result = try await Network.redeemUnlock(
                unlockURL: unlockURL, code: code,
                udid: DeviceUDID.current(), key: source.unlockKey)
            guard result.ok else {
                source.isUnlocked = false
                source.lastError = result.message
                    + (DeviceUDID.isRealUDID ? "" : "（本机没拿到真 UDID，可在解锁页手填 UDID 再试）")
                if let current = sources.firstIndex(where: { $0.id == id }) { sources[current] = source }
                persistSources()
                return source.lastError
            }
            source.isUnlocked = true
            source.unlockedAt = Date()
            source.lastError = nil
            if let current = sources.firstIndex(where: { $0.id == id }) { sources[current] = source }
            persistSources()
            if refetch { await refreshSource(id: id) }
            return nil
        } catch {
            return "兑换失败：\(Network.chineseMessage(for: error))"
        }
    }

    /// 补填/更换/清除解锁码（只存钥匙串），填了立刻兑换+重拉
    func setUnlockCode(id: String, code: String) async -> String? {
        guard sources.contains(where: { $0.id == id }) else { return "源不存在" }
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        UnlockKeychain.setCode(cleaned.isEmpty ? nil : cleaned, forSourceUrl: id)
        if cleaned.isEmpty {
            if let index = sources.firstIndex(where: { $0.id == id }) {
                sources[index].isUnlocked = false
                sources[index].unlockedAt = nil
                persistSources()
            }
            return nil
        }
        return await redeemSource(id: id, refetch: true)
    }

    func hasUnlockCode(id: String) -> Bool {
        UnlockKeychain.code(forSourceUrl: id) != nil
    }

    // MARK: - App 内检测更新（查源里自己的条目）

    /// 启动时调用一次：任务挂在 store 自己身上，开屏淡出/切页不会取消它。
    func startUpdateCheckIfNeeded() {
        guard !updateCheckedThisLaunch, updateTask == nil else { return }
        updateCheckedThisLaunch = true
        updateTask = Task { [weak self] in
            // 等开屏淡出再查，弹窗不跟开屏打架；失败不打扰用户
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            _ = await self?.checkForUpdate(manual: false)
            self?.updateTask = nil
        }
    }

    /// 点「稍后」：本次启动不再弹，下次打开再查。
    func dismissUpdateForThisLaunch() {
        updateDismissedThisLaunch = true
        availableUpdate = nil
    }

    /// 点「忽略此版」：记住该版本号，之后启动自动检查不再为这一版弹窗；
    /// 出了更高版本仍会提醒，设置里手动「检查更新」也照样能看到这一版。
    func ignoreAvailableUpdate() {
        if let version = availableUpdate?.version, !version.isEmpty {
            defaults.set(version, forKey: Keys.ignoredUpdateVersion)
        }
        dismissUpdateForThisLaunch()
    }

    /// 更新公告：版本变了且没关提醒就弹窗；首次安装只记版本不弹
    func checkAnnouncementIfNeeded() {
        let seen = defaults.string(forKey: Keys.lastSeenVersion)
        if seen == nil {
            defaults.set(AppConfig.currentVersion, forKey: Keys.lastSeenVersion)
        } else if seen != AppConfig.currentVersion, !announcementMuted {
            showAnnouncement = true
        }
    }
    func dismissAnnouncement(mute: Bool) {
        defaults.set(AppConfig.currentVersion, forKey: Keys.lastSeenVersion)
        if mute { announcementMuted = true }
        showAnnouncement = false
    }

    /// 查赖猫软件源 source.json 里自己的条目（按 bundleId 匹配），与当前版本比较。
    /// 选源里条目不选 GitHub Release 接口：发版流程本来就同步 source.json，
    /// 条目自带版本号+更新说明+IPA 直链+大小，且不吃 GitHub 接口 60 次/小时限额，
    /// 还能复用现成的源解析；代价是 source.json 没同步时不会提醒（发版同步规矩兜底）。
    /// 自动检查失败静默（返回 nil）；手动检查返回中文结果文案（含已是最新/失败原因）。
    /// 发现新版时写入 availableUpdate 供弹窗/设置页跳转详情；
    /// 自动检查遇到用户忽略过的版本不弹窗，手动检查不受忽略影响。
    @discardableResult
    func checkForUpdate(manual: Bool) async -> String? {
        if isCheckingUpdate { return manual ? "正在检查更新，稍等一下" : nil }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        // 带时间戳绕过 raw CDN 缓存，避免刚发版查不到
        var components = URLComponents(url: AppConfig.presetSourceURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
        guard let url = components?.url else {
            return manual ? "检查更新失败：源链接不合法" : nil
        }
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let result = try await Network.fetch(url: url)
                let data = result.data
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try Network.parseSource(
                        data: data,
                        sourceUrl: AppConfig.presetSourceURL.absoluteString
                    )
                }.value
                guard let own = parsed.apps.first(where: {
                    ($0.bundleId ?? "").lowercased() == AppConfig.bundleId
                }) else {
                    return manual ? "源里没找到赖猫软件源的条目，稍后再试" : nil
                }
                if isVersion(own.version, newerThan: AppConfig.currentVersion) {
                    let ignored = defaults.string(forKey: Keys.ignoredUpdateVersion)
                    if manual || (!updateDismissedThisLaunch && own.version != ignored) {
                        availableUpdate = own
                    }
                    return "发现新版 \(own.version ?? "")"
                }
                availableUpdate = nil
                return manual ? "已经是最新版 \(AppConfig.currentVersion) 了" : nil
            } catch {
                lastError = error
                // 请求被系统中断自动重试，真失败才收尾（同目录刷新对策）
                if Network.isCancellation(error), attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 600_000_000)
                    continue
                }
                break
            }
        }
        guard manual else { return nil }
        let reason = lastError.map { Network.chineseMessage(for: $0) } ?? "拉取失败"
        return "检查更新失败：\(reason)，稍后再试"
    }

    // MARK: - 软件源管理

    /// 添加源：先拉取解析成功才入库；返回 nil 表示成功，否则是错误文案。
    func addSource(urlString: String, unlockCode: String = "") async -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme,
              scheme == "http" || scheme == "https" else {
            return "链接不合法，粘贴完整的 http(s) JSON 源链接"
        }
        if sources.contains(where: { $0.url == trimmed }) {
            return "这个源已经订阅过了"
        }
        let cleanedCode = unlockCode.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let fetchURL = cleanedCode.isEmpty ? url
                : Network.urlWithUnlock(url, code: cleanedCode, udid: DeviceUDID.current())
            var headers: [String: String] = [:]
            if !cleanedCode.isEmpty { headers["X-Unlock-Code"] = cleanedCode }
            let udid = DeviceUDID.current()
            if !udid.isEmpty { headers["X-UDID"] = udid }
            let result = try await Network.fetch(url: fetchURL, headers: headers)
            let data = result.data
            let parsed = try await Task.detached(priority: .userInitiated) {
                try Network.parseSource(data: data, sourceUrl: trimmed)
            }.value
            let name = parsed.name ?? (url.host ?? "未命名软件源")
            let apps = parsed.apps.map { app -> CatalogApp in
                var copy = app
                if copy.sourceName == nil { copy.sourceName = name }
                return copy
            }
            var subscription = SourceSubscription(
                name: name,
                url: trimmed,
                iconUrl: parsed.iconUrl,
                enabled: true,
                isPreset: false,
                health: result.latencyMs > 3000 ? .slow : .ok,
                latencyMs: result.latencyMs,
                lastCheckedAt: Date(),
                lastError: nil,
                etag: result.etag,
                apps: apps
            )
            subscription.unlockURL = parsed.unlockURL
            subscription.payURL = parsed.payURL
            subscription.unlockKey = parsed.unlockKey
            subscription.needsUnlock = parsed.needsUnlock
            sources.append(subscription)
            if !cleanedCode.isEmpty {
                UnlockKeychain.setCode(cleanedCode, forSourceUrl: trimmed)
            }
            recomputeDerived()
            persistSources()
            // 加锁源填了码立刻兑换；兑换失败源也保留，卡片上可补填/重试
            if parsed.needsUnlock, !cleanedCode.isEmpty {
                if let error = await redeemSource(id: trimmed, refetch: true) {
                    return "源已添加，但解锁没成功：\(error)。可在源卡片点「解锁」补填重试"
                }
            }
            return nil
        } catch {
            let hint = cleanedCode.isEmpty
                ? "。如果这个源需要解锁码，在下面填上解锁码再添加" : ""
            return "添加失败：\(Network.chineseMessage(for: error))\(hint)"
        }
    }

    func removeSource(id: String) {
        UnlockKeychain.setCode(nil, forSourceUrl: id)
        sources.removeAll { $0.id == id } // 1.1.3：预置源也可删
        recomputeDerived()
        persistSources()
    }

    /// 内置源开关（设置页）：开=订阅显示并拉取，关=移除订阅
    func isPresetSourceOn(url: String) -> Bool { sources.contains { $0.url == url } }
    func setPresetSource(url: String, on: Bool) {
        if on {
            guard !isPresetSourceOn(url: url),
                  let preset = Self.presetSources().first(where: { $0.url == url }) else { return }
            sources.append(preset)
            recomputeDerived(); persistSources()
            Task { await refreshSource(id: preset.id) }
        } else {
            sources.removeAll { $0.url == url }
            recomputeDerived(); persistSources()
        }
    }

    /// 源排序：手动上移/下移，或按名称/条数/最近更新一键排，顺序落盘持久化
    func moveSource(id: String, offset: Int) {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { return }
        let j = i + offset
        guard sources.indices.contains(j) else { return }
        sources.swapAt(i, j)
        sourceSortMode = "manual"
        recomputeDerived(); persistSources()
    }
    /// 长按拖动调顺序：移到目标位，落盘持久化
    func moveSource(from: Int, to: Int) {
        guard sources.indices.contains(from), sources.indices.contains(to), from != to else { return }
        let item = sources.remove(at: from)
        sources.insert(item, at: to)
        sourceSortMode = "manual"
        recomputeDerived(); persistSources()
    }
    func sortSources(mode: String) {
        sourceSortMode = mode
        switch mode {
        case "name": sources.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        case "count": sources.sort { $0.apps.count > $1.apps.count }
        case "recent": sources.sort { ($0.lastCheckedAt ?? .distantPast) > ($1.lastCheckedAt ?? .distantPast) }
        default: break
        }
        recomputeDerived(); persistSources()
    }
    /// 校验 Token 并显示配额：剩余/上限/重置时间，失败中文提示
    func checkTokenQuota() async {
        tokenChecking = true; defer { tokenChecking = false }
        // 先清洗再存回：粘贴带的空格/换行/Bearer 前缀不再让正确令牌吃 401
        let cleaned = Network.sanitizeToken(githubToken)
        if let cleaned, cleaned != githubToken { githubToken = cleaned }
        do {
            let q = try await Network.fetchRateLimit(token: cleaned)
            let reset = q.reset.map { Format.fullDate($0) ?? "" } ?? ""
            let kind = cleaned == nil ? "未填 Token（匿名）"
                : (cleaned!.hasPrefix("github_pat_") ? "fine-grained Token" : "classic Token")
            tokenQuota = "校验通过（\(kind)）：配额剩余 \(q.remaining) / \(q.limit) 次"
                + (reset.isEmpty ? "" : "，\(reset) 重置")
        } catch let NetError.http(code, _) where code == 401 {
            tokenQuota = "校验失败：GitHub 拒绝了这个 Token（401）。已自动清理粘贴格式，仍被拒说明令牌已失效/被撤销，请重新生成后粘贴"
        } catch let NetError.http(code, _) where code == 403 {
            tokenQuota = "校验失败：GitHub 返回 403，可能是接口限流或令牌权限不足，稍后再试"
        } catch {
            tokenQuota = "校验失败：\(Network.chineseMessage(for: error))"
        }
    }

    func setSourceEnabled(id: String, enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].enabled = enabled
        recomputeDerived()
        persistSources()
        if enabled {
            Task { await refreshSource(id: id) }
        }
    }

    // MARK: - 收藏追更

    func isFavorite(_ app: CatalogApp) -> Bool {
        favorites.contains { $0.id == app.id }
    }

    func toggleFavorite(_ app: CatalogApp) {
        if isFavorite(app) {
            favorites.removeAll { $0.id == app.id }
        } else {
            favorites.insert(
                Favorite(
                    app: app,
                    knownVersion: app.version,
                    skippedVersion: nil,
                    paused: false,
                    addedAt: Date(),
                    etag: nil
                ),
                at: 0
            )
        }
        persistFavorites()
    }

    func removeFavorite(id: String) {
        favorites.removeAll { $0.id == id }
        persistFavorites()
    }

    /// 收藏的最新已知条目（本地数据优先，其次收藏快照）
    func latestForFavorite(_ favorite: Favorite) -> CatalogApp {
        latestEntry(for: favorite.app) ?? favorite.app
    }

    func favoriteHasUpdate(_ favorite: Favorite) -> Bool {
        if favorite.paused { return false }
        let latest = latestForFavorite(favorite)
        guard isVersion(latest.version, newerThan: favorite.knownVersion) else { return false }
        if let skipped = favorite.skippedVersion, latest.version == skipped { return false }
        return true
    }

    var favoritesWithUpdates: [Favorite] {
        favorites.filter { favoriteHasUpdate($0) }
    }

    func markFavoriteUpdated(id: String) {
        guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
        let latest = latestForFavorite(favorites[index])
        favorites[index].app = latest
        favorites[index].knownVersion = latest.version
        favorites[index].skippedVersion = nil
        persistFavorites()
    }

    func skipFavoriteVersion(id: String) {
        guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[index].skippedVersion = latestForFavorite(favorites[index]).version
        persistFavorites()
    }

    func setFavoritePaused(id: String, paused: Bool) {
        guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[index].paused = paused
        persistFavorites()
    }

    /// 打开 App 自动核对：本地目录/源已刷新过一轮；有仓库的收藏再用 ETag 查 GitHub 最新 Release。
    func checkFavorites() async {
        for favorite in favorites where !favorite.paused {
            guard let repo = favorite.app.repo, !repo.isEmpty else { continue }
            // 本地已经知道有更新就不必再请求
            if favoriteHasUpdate(favorite) { continue }
            do {
                let release = try await Network.fetchLatestRelease(
                    repo: repo,
                    etag: favorite.etag,
                    token: githubToken.isEmpty ? nil : githubToken
                )
                guard let index = favorites.firstIndex(where: { $0.id == favorite.id }) else { continue }
                if release.notModified { continue }
                favorites[index].etag = release.etag
                if isVersion(release.version, newerThan: favorites[index].knownVersion) {
                    var updated = favorites[index].app
                    updated.version = release.version
                    if let size = release.sizeBytes { updated.sizeBytes = size }
                    if let url = release.downloadUrl { updated.downloadUrl = url }
                    if let date = release.publishedAt { updated.updatedAt = date }
                    if let notes = release.notes { updated.versionNotes = notes }
                    favorites[index].app = updated
                }
            } catch {
                // 核对失败不打扰，保留旧状态
                continue
            }
        }
        persistFavorites()
    }

    // MARK: - GitHub 搜索兜底

    func searchGitHub(query: String) async throws -> [CatalogApp] {
        try await Network.searchGitHub(
            query: query,
            token: githubToken.isEmpty ? nil : githubToken
        )
    }

    // MARK: - 手动录入单个软件

    func addManualApp(name: String, iconUrl: String, version: String, bundleId: String, downloadUrl: String, summary: String) {
        let app = CatalogApp(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            bundleId: bundleId.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            iconUrl: iconUrl.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            version: version.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            downloadUrl: downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            updatedAt: Date(), origin: .manual, sourceName: "手动录入")
        manualApps.removeAll { $0.id == app.id }
        manualApps.insert(app, at: 0)
        persistManualApps(); recomputeDerived()
    }

    // MARK: - 网站自动导入（1.1.5）

    /// 本地已有去重键：双目录 + 已订阅源 + 手动/网站导入池
    var existingDedupKeys: Set<String> {
        var keys = Set<String>()
        for app in mergedCatalogCache + manualApps + sources.flatMap({ $0.apps }) {
            keys.formUnion(app.dedupKeys)
            if let url = app.downloadUrl { keys.insert("url:" + url) }
        }
        return keys
    }

    func scanWebsite(urlString: String) async throws -> WebsiteScanResult {
        try await WebsiteImporter.scan(urlString: urlString, existingKeys: existingDedupKeys)
    }

    /// 勾选导入到本地池（标「网站导入·域名」），返回实际新增数（去重后）
    @discardableResult
    func importWebsiteApps(_ apps: [CatalogApp]) -> Int {
        var seen = existingDedupKeys
        var added = 0
        for app in apps {
            let keys = app.dedupKeys + ["url:" + (app.downloadUrl ?? "")]
            if keys.contains(where: { seen.contains($0) }) { continue }
            seen.formUnion(keys)
            manualApps.insert(app, at: 0)
            added += 1
        }
        if added > 0 { persistManualApps(); recomputeDerived() }
        return added
    }

    func removeManualApp(id: String) {
        manualApps.removeAll { $0.id == id }
        persistManualApps(); recomputeDerived()
    }

    /// 导出为 AltSource 条目 JSON，可粘进自己的 source.json 同步
    func exportManualAppsJSON() -> String {
        let entries: [[String: Any]] = manualApps.map { app in
            var e: [String: Any] = ["name": app.name, "bundleIdentifier": app.bundleId ?? "",
                                    "developerName": "手动录入", "localizedDescription": app.summary ?? "",
                                    "iconURL": app.iconUrl ?? ""]
            e["versions"] = [["version": app.version ?? "1.0", "downloadURL": app.downloadUrl ?? ""]]
            return e
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["apps": entries],
                    options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: - 导入导出（不含 GitHub Token）

    struct Backup: Codable {
        var version: Int
        var exportedAt: Date
        var sources: [SourceSubscription]
        var favorites: [Favorite]
        var defaultSignerId: String
        var customSignerName: String
        var customSignerTemplate: String
        var appearance: String
        var splashEnabled: Bool
        var deleteAfterTransfer: Bool?
        var directLinkRoute: String?
    }

    func exportData() throws -> Data {
        let backup = Backup(
            version: 1,
            exportedAt: Date(),
            sources: sources,
            favorites: favorites,
            defaultSignerId: defaultSignerId,
            customSignerName: customSignerName,
            customSignerTemplate: customSignerTemplate,
            appearance: appearance.rawValue,
            splashEnabled: splashEnabled,
            deleteAfterTransfer: deleteAfterTransfer,
            directLinkRoute: directLinkRoute
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    func importData(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(Backup.self, from: data)
        // 预置源始终保留在最前
        var merged = backup.sources
        if !merged.contains(where: { $0.isPreset }) {
            merged.insert(Self.presetSource(), at: 0)
        }
        sources = merged
        favorites = backup.favorites
        defaultSignerId = backup.defaultSignerId
        customSignerName = backup.customSignerName
        customSignerTemplate = backup.customSignerTemplate
        appearance = AppearanceMode(rawValue: backup.appearance) ?? .system
        splashEnabled = backup.splashEnabled
        if let value = backup.deleteAfterTransfer { deleteAfterTransfer = value }
        if let value = backup.directLinkRoute { directLinkRoute = value }
        recomputeDerived()
        persistSources()
        persistFavorites()
    }

    // MARK: - 本地持久化

    private var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("LaimaoSource", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadPersisted() {
        // 大源缓存可达十几 MB：后台解码，不堵启动主线程
        let dir = supportDir
        Task.detached(priority: .userInitiated) { [weak self] in
            var loadedSources: [SourceSubscription]?
            var loadedFavorites: [Favorite]?
            var loadedCatalog: [String: [CatalogApp]]?
            var loadedManual: [CatalogApp]?
            if let data = try? Data(contentsOf: dir.appendingPathComponent("sources.json")) {
                loadedSources = try? JSONDecoder().decode([SourceSubscription].self, from: data)
            }
            if let data = try? Data(contentsOf: dir.appendingPathComponent("favorites.json")) {
                loadedFavorites = try? JSONDecoder().decode([Favorite].self, from: data)
            }
            if let data = try? Data(contentsOf: dir.appendingPathComponent("catalog-cache.json")) {
                loadedCatalog = try? JSONDecoder().decode([String: [CatalogApp]].self, from: data)
            }
            if let data = try? Data(contentsOf: dir.appendingPathComponent("manual-apps.json")) {
                loadedManual = try? JSONDecoder().decode([CatalogApp].self, from: data)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if var loadedSources, !loadedSources.isEmpty {
                    // 解析规则升级（1.0.4 简介、1.0.5 图标字段全兼容）后，
                    // 旧 ETag 会让服务器回 304、缓存永远补不上：清掉强制重拉，
                    // 图标负缓存一并清，旧失败结果不钉死
                    if self.defaults.integer(forKey: "parseVersion") < 3 {
                        for index in loadedSources.indices { loadedSources[index].etag = nil }
                        self.catalogEtags = [:]
                        IconCache.shared.clearFailures()
                        self.defaults.set(3, forKey: "parseVersion")
                    }
                    self.sources = loadedSources
                }
                if let loadedFavorites { self.favorites = loadedFavorites }
                if let loadedManual { self.manualApps = loadedManual }
                if let loadedCatalog {
                    self.laimaoApps = loadedCatalog["laimao"] ?? []
                    self.polarisApps = loadedCatalog["polaris"] ?? []
                }
                self.recomputeDerived()
            }
        }
    }

    private func persistSources() { write(sources, to: "sources.json") }
    private func persistFavorites() { write(favorites, to: "favorites.json") }
    private func persistManualApps() { write(manualApps, to: "manual-apps.json") }
    private func persistCatalogCache() {
        write(["laimao": laimaoApps, "polaris": polarisApps], to: "catalog-cache.json")
    }

    private func write<T: Encodable>(_ value: T, to file: String) {
        // 编码+落盘放后台并防抖合并：大源缓存十几 MB，
        // 旧版每次状态变化都整表编码写盘，滑动时抢资源
        persistTasks[file]?.cancel()
        let url = supportDir.appendingPathComponent(file)
        persistTasks[file] = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(value) {
                try? data.write(to: url, options: [.atomic])
            }
        }
    }
}
