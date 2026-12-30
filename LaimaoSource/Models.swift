import Foundation

/// 条目来源，界面上始终标注，不冒充。
enum CatalogOrigin: String, Codable, Hashable {
    case laimao      // 赖猫目录
    case polaris     // Polaris 目录
    case source      // 用户订阅的软件源
    case github      // GitHub 搜索

    var label: String {
        switch self {
        case .laimao: return "赖猫目录"
        case .polaris: return "Polaris 目录"
        case .source: return "软件源"
        case .github: return "GitHub"
        }
    }
}

struct AppVersionEntry: Codable, Hashable, Identifiable {
    var version: String
    var date: Date?
    var downloadUrl: String?
    var sizeBytes: Int64?
    var minOS: String?
    var notes: String?

    var id: String { version + "|" + (downloadUrl ?? "") }
}

/// 统一的应用条目：赖猫目录 / Polaris 目录 / 软件源 / GitHub 搜索都归一成它。
struct CatalogApp: Codable, Hashable, Identifiable {
    /// 稳定 id：优先 bundleId，其次仓库，最后名称+来源
    var id: String
    var name: String
    var bundleId: String?
    var iconUrl: String?
    var summary: String?
    var detailText: String?
    var category: String?
    var version: String?
    var sizeBytes: Int64?
    var downloadUrl: String?
    /// GitHub 仓库 "owner/name"
    var repo: String?
    var updatedAt: Date?
    var stars: Int?
    var minOS: String?
    var origin: CatalogOrigin
    /// 来源源名称（origin == .source 时）
    var sourceName: String?
    var sourceUrl: String?
    var featured: Bool
    var versionNotes: String?
    var versions: [AppVersionEntry]

    init(
        name: String,
        bundleId: String? = nil,
        iconUrl: String? = nil,
        summary: String? = nil,
        detailText: String? = nil,
        category: String? = nil,
        version: String? = nil,
        sizeBytes: Int64? = nil,
        downloadUrl: String? = nil,
        repo: String? = nil,
        updatedAt: Date? = nil,
        stars: Int? = nil,
        minOS: String? = nil,
        origin: CatalogOrigin,
        sourceName: String? = nil,
        sourceUrl: String? = nil,
        featured: Bool = false,
        versionNotes: String? = nil,
        versions: [AppVersionEntry] = []
    ) {
        self.name = name
        self.bundleId = bundleId
        self.iconUrl = iconUrl
        self.summary = summary
        self.detailText = detailText
        self.category = category
        self.version = version
        self.sizeBytes = sizeBytes
        self.downloadUrl = downloadUrl
        self.repo = repo
        self.updatedAt = updatedAt
        self.stars = stars
        self.minOS = minOS
        self.origin = origin
        self.sourceName = sourceName
        self.sourceUrl = sourceUrl
        self.featured = featured
        self.versionNotes = versionNotes
        self.versions = versions
        if let bundleId, !bundleId.isEmpty {
            self.id = "bundle:" + bundleId.lowercased()
        } else if let repo, !repo.isEmpty {
            self.id = "repo:" + repo.lowercased()
        } else {
            self.id = "name:" + origin.rawValue + ":" + name.lowercased()
        }
    }

    /// 去重键：bundleId 优先，其次仓库，最后名称
    var dedupKeys: [String] {
        var keys: [String] = []
        if let bundleId, !bundleId.isEmpty { keys.append("bundle:" + bundleId.lowercased()) }
        if let repo, !repo.isEmpty { keys.append("repo:" + repo.lowercased()) }
        keys.append("name:" + name.lowercased())
        return keys
    }

    var originLabel: String {
        if origin == .source, let sourceName, !sourceName.isEmpty { return sourceName }
        return origin.label
    }
}

enum SourceHealth: String, Codable, Hashable {
    case unknown, ok, slow, failed

    var label: String {
        switch self {
        case .unknown: return "未检查"
        case .ok: return "正常"
        case .slow: return "缓慢"
        case .failed: return "拉取失败"
        }
    }
}

/// 用户订阅的一个软件源（含上次成功拉取的缓存，失败不白屏）。
struct SourceSubscription: Codable, Hashable, Identifiable {
    var id: String { url }
    var name: String
    var url: String
    var iconUrl: String?
    var enabled: Bool
    var isPreset: Bool
    var health: SourceHealth
    var latencyMs: Int?
    var lastCheckedAt: Date?
    var lastError: String?
    var etag: String?
    var apps: [CatalogApp]
}

/// 收藏即追更：记下收藏/已更时的版本，打开 App 自动核对。
struct Favorite: Codable, Hashable, Identifiable {
    var id: String { app.id }
    var app: CatalogApp
    /// 已知/已安装版本（收藏时版本，标记已更后更新）
    var knownVersion: String?
    /// 跳过的版本（该版本不再提醒，更高版本仍提醒）
    var skippedVersion: String?
    var paused: Bool
    var addedAt: Date
    /// 追更核对用的 ETag（GitHub Releases 条件请求）
    var etag: String?
}

enum SortMode: String, CaseIterable, Identifiable {
    case recommended = "综合推荐"
    case recent = "最近更新"
    case stars = "最多星标"
    var id: String { rawValue }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"
    var id: String { rawValue }
}

/// 版本号比较：按数字段逐段比，非数字部分忽略；"1.4.1" > "1.4.0"。
func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
    func parts(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
    }
    let pa = parts(a)
    let pb = parts(b)
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0
        let y = i < pb.count ? pb[i] : 0
        if x != y { return x > y ? .orderedDescending : .orderedAscending }
    }
    return .orderedSame
}

func isVersion(_ candidate: String?, newerThan known: String?) -> Bool {
    guard let candidate, !candidate.isEmpty else { return false }
    guard let known, !known.isEmpty else { return false }
    return compareVersions(candidate, known) == .orderedDescending
}
