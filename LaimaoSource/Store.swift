import Foundation

/// 全局状态：双目录、软件源订阅、收藏追更、设置。
/// 数据只存本机（Application Support JSON + UserDefaults），拉取失败保留缓存不白屏。
@MainActor
final class AppStore: ObservableObject {
    @Published var laimaoApps: [CatalogApp] = []
    @Published var polarisApps: [CatalogApp] = []
    @Published var sources: [SourceSubscription] = []
    @Published var favorites: [Favorite] = []
    @Published var isRefreshing = false
    @Published var lastRefreshAt: Date?
    @Published var statusMessage: String?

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
    @Published var githubToken: String {
        didSet { defaults.set(githubToken, forKey: Keys.githubToken) }
    }

    private let defaults = UserDefaults.standard
    private var catalogEtags: [String: String] = [:]
    private var refreshTask: Task<Void, Never>?
    private var refreshToken = 0

    private enum Keys {
        static let defaultSigner = "defaultSignerId"
        static let customSignerName = "customSignerName"
        static let customSignerTemplate = "customSignerTemplate"
        static let appearance = "appearance"
        static let splash = "splashEnabled"
        static let githubToken = "githubToken"
        static let catalogEtags = "catalogEtags"
    }

    init() {
        defaultSignerId = defaults.string(forKey: Keys.defaultSigner) ?? "lcsign"
        customSignerName = defaults.string(forKey: Keys.customSignerName) ?? ""
        customSignerTemplate = defaults.string(forKey: Keys.customSignerTemplate) ?? ""
        appearance = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        splashEnabled = defaults.object(forKey: Keys.splash) as? Bool ?? true
        githubToken = defaults.string(forKey: Keys.githubToken) ?? ""
        catalogEtags = defaults.dictionary(forKey: Keys.catalogEtags) as? [String: String] ?? [:]
        loadPersisted()
        if sources.isEmpty {
            sources = [Self.presetSource()]
            persistSources()
        }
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

    /// 双目录合并去重：赖猫优先，其次 Polaris；按 bundleId/仓库/名称判重。
    var mergedCatalogApps: [CatalogApp] {
        var seen = Set<String>()
        var result: [CatalogApp] = []
        for app in laimaoApps + polarisApps {
            if app.dedupKeys.contains(where: { seen.contains($0) }) { continue }
            seen.formUnion(app.dedupKeys)
            result.append(app)
        }
        return result
    }

    /// 赖猫精选：预置源条目优先，没有时用赖猫目录。
    var featuredApps: [CatalogApp] {
        if let preset = sources.first(where: { $0.isPreset }), !preset.apps.isEmpty {
            return preset.apps
        }
        return laimaoApps
    }

    /// 开源库热度雷达：双目录合并后去掉已在精选里的。
    var radarApps: [CatalogApp] {
        let featuredKeys = Set(featuredApps.flatMap { $0.dedupKeys })
        return mergedCatalogApps.filter { app in
            !app.dedupKeys.contains(where: { featuredKeys.contains($0) })
        }
    }

    var enabledSourceApps: [CatalogApp] {
        sources.filter { $0.enabled }.flatMap { $0.apps }
    }

    /// 本地全部条目（目录+源，去重，目录优先）供搜索。
    var allLocalApps: [CatalogApp] {
        var seen = Set<String>()
        var result: [CatalogApp] = []
        for app in mergedCatalogApps + enabledSourceApps {
            if app.dedupKeys.contains(where: { seen.contains($0) }) { continue }
            seen.formUnion(app.dedupKeys)
            result.append(app)
        }
        return result
    }

    func sorted(_ apps: [CatalogApp], by mode: SortMode) -> [CatalogApp] {
        switch mode {
        case .recommended:
            return apps.sorted { a, b in
                if a.featured != b.featured { return a.featured }
                let sa = a.stars ?? 0, sb = b.stars ?? 0
                if sa != sb { return sa > sb }
                return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
            }
        case .recent:
            return apps.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        case .stars:
            return apps.sorted { ($0.stars ?? 0) > ($1.stars ?? 0) }
        }
    }

    /// 在本地数据里找同一应用的最新条目（详情/追更用）。
    func latestEntry(for app: CatalogApp) -> CatalogApp? {
        let keys = Set(app.dedupKeys)
        let candidates = allLocalApps.filter { !Set($0.dedupKeys).isDisjoint(with: keys) }
        return candidates.max { a, b in
            compareVersions(a.version ?? "0", b.version ?? "0") == .orderedAscending
        }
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

    private func performRefresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        var errors: [String] = []

        await refreshCatalog(url: AppConfig.laimaoCatalogURL, origin: .laimao) { [weak self] apps in
            self?.laimaoApps = apps
        } onError: { errors.append("赖猫目录\($0)") }

        await refreshCatalog(url: AppConfig.polarisCatalogURL, origin: .polaris) { [weak self] apps in
            self?.polarisApps = apps
        } onError: { errors.append("Polaris 目录\($0)") }

        for source in sources where source.enabled {
            await refreshSource(id: source.id)
        }

        await checkFavorites()
        lastRefreshAt = Date()
        persistCatalogCache()
        statusMessage = errors.isEmpty ? nil : errors.joined(separator: "；")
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
                let apps = try Network.parseCatalog(data: result.data, origin: origin)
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
        guard let url = URL(string: sources[index].url) else {
            sources[index].health = .failed
            sources[index].lastError = "链接不合法"
            persistSources()
            return
        }
        do {
            let result = try await Network.fetch(url: url, etag: sources[index].etag)
            sources[index].lastCheckedAt = Date()
            sources[index].latencyMs = result.latencyMs
            if result.notModified {
                sources[index].health = result.latencyMs > 3000 ? .slow : .ok
                sources[index].lastError = nil
            } else {
                let parsed = try Network.parseSource(data: result.data, sourceUrl: sources[index].url)
                if let name = parsed.name, !name.isEmpty { sources[index].name = name }
                if let icon = parsed.iconUrl { sources[index].iconUrl = icon }
                // 给每条补上源名标注
                sources[index].apps = parsed.apps.map { app in
                    var copy = app
                    if copy.sourceName == nil { copy.sourceName = sources[index].name }
                    return copy
                }
                sources[index].etag = result.etag
                sources[index].health = result.latencyMs > 3000 ? .slow : .ok
                sources[index].lastError = nil
            }
        } catch {
            // 失败保留上次缓存，只标健康状态
            sources[index].health = .failed
            sources[index].lastCheckedAt = Date()
            sources[index].lastError = Network.chineseMessage(for: error)
        }
        persistSources()
    }

    // MARK: - 软件源管理

    /// 添加源：先拉取解析成功才入库；返回 nil 表示成功，否则是错误文案。
    func addSource(urlString: String) async -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme,
              scheme == "http" || scheme == "https" else {
            return "链接不合法，粘贴完整的 http(s) JSON 源链接"
        }
        if sources.contains(where: { $0.url == trimmed }) {
            return "这个源已经订阅过了"
        }
        do {
            let result = try await Network.fetch(url: url)
            let parsed = try Network.parseSource(data: result.data, sourceUrl: trimmed)
            let name = parsed.name ?? (url.host ?? "未命名软件源")
            let apps = parsed.apps.map { app -> CatalogApp in
                var copy = app
                if copy.sourceName == nil { copy.sourceName = name }
                return copy
            }
            sources.append(SourceSubscription(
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
            ))
            persistSources()
            return nil
        } catch {
            return "添加失败：\(Network.chineseMessage(for: error))"
        }
    }

    func removeSource(id: String) {
        sources.removeAll { $0.id == id && !$0.isPreset }
        persistSources()
    }

    func setSourceEnabled(id: String, enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].enabled = enabled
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
            splashEnabled: splashEnabled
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
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("sources.json")),
           let decoded = try? JSONDecoder().decode([SourceSubscription].self, from: data) {
            sources = decoded
        }
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("favorites.json")),
           let decoded = try? JSONDecoder().decode([Favorite].self, from: data) {
            favorites = decoded
        }
        if let data = try? Data(contentsOf: supportDir.appendingPathComponent("catalog-cache.json")),
           let decoded = try? JSONDecoder().decode([String: [CatalogApp]].self, from: data) {
            laimaoApps = decoded["laimao"] ?? []
            polarisApps = decoded["polaris"] ?? []
        }
    }

    private func persistSources() { write(sources, to: "sources.json") }
    private func persistFavorites() { write(favorites, to: "favorites.json") }
    private func persistCatalogCache() {
        write(["laimao": laimaoApps, "polaris": polarisApps], to: "catalog-cache.json")
    }

    private func write<T: Encodable>(_ value: T, to file: String) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: supportDir.appendingPathComponent(file), options: [.atomic])
        }
    }
}
