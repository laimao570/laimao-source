import Foundation

/// 条目来源，界面上始终标注，不冒充。
enum CatalogOrigin: String, Codable, Hashable {
    case laimao      // 赖猫目录
    case polaris     // Polaris 目录
    case source      // 用户订阅的软件源
    case github      // GitHub 搜索
    case manual      // 手动录入

    var label: String {
        switch self {
        case .laimao: return "赖猫收录"
        case .polaris: return "赖猫收录"
        case .source: return "软件源"
        case .github: return "GitHub"
        case .manual: return "手动录入"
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
    /// 源内加锁条目（isNeedlock/lock）：未解锁时下载可能被源站拦
    var isLocked: Bool?
    var locked: Bool { isLocked == true }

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
        versions: [AppVersionEntry] = [],
        isLocked: Bool? = nil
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
        self.isLocked = isLocked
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

    /// 简介统一入口：各源键名不一（N1 等源把简介放在 versionDescription，
    /// 旧版解析进了 versionNotes），列表/详情都从这里取，
    /// 旧缓存不用刷新也能立刻显示简介。
    var introText: String? {
        for candidate in [detailText, summary, versionNotes, versions.first?.notes] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return candidate
            }
        }
        return nil
    }

    /// 统一分类：旧缓存/第三方源没标或标得五花八门时，按名称与简介现场归类。
    var appCategory: AppCategory {
        // 解析时已定类的直接用，不再跑关键词分类（两万条列表每行都算会卡）
        if let category, let known = AppCategory(rawValue: category) { return known }
        return AppCategory.classify(raw: category, name: name, summary: summary, detail: detailText)
    }

    func matchesCategory(_ filter: CategoryFilter) -> Bool {
        filter == .all || appCategory.rawValue == filter.rawValue
    }
}

/// 全 App 统一的七大分类（发现/搜索/源详情共用同一套筛选）。
enum AppCategory: String, CaseIterable, Codable, Hashable {
    case game = "游戏"
    case media = "影音"
    case tool = "工具"
    case social = "社交"
    case reading = "阅读"
    case signer = "签名与容器"
    case other = "其他"

    /// 已知条目逐条定类（双目录现有条目），不靠关键词猜。
    private static let overrides: [String: AppCategory] = [
        // 赖猫目录 / 赖猫精选
        "meowlody": .media, "meowdrama": .media, "赖猫软件源": .tool, "polaris": .tool,
        "altstore": .signer, "sidestore": .signer, "feather": .signer, "livecontainer": .signer,
        "trollapps": .signer, "utm": .tool, "ish": .tool, "piliplus": .media, "kazumi": .media,
        "yattee": .media, "hackers": .reading, "aidoku": .reading, "hiddify": .tool,
        "stikdebug": .tool, "bhtwitter": .social, "ppsspp": .game, "delta": .game,
        "purekfd": .tool, "cowabunga": .tool, "misaka": .tool,
        // Polaris 目录（其 category 全是 other，按用途逐条定）
        "i短剧": .media, "红果果": .media, "xmgo": .media, "openuu": .tool, "relay": .tool,
        "gestaltx": .tool, "sphere.": .tool, "clash-dash": .tool, "gitvault": .tool,
        "provenance": .game, "spotube": .media, "pilipalax": .media, "eso": .reading,
        "文析助手": .tool, "selene": .media, "随身听书": .reading, "azusa-player": .media,
        "hghubx": .media, "yidarule": .tool, "hentai-park": .media, "dsh-go": .tool,
        "oneapp": .other, "getipa": .signer, "trollrecorder": .tool, "piko": .tool,
        "mydouyin": .media, "kmusic": .media, "bilisponsorblock-ios": .tool, "facet": .tool,
    ]

    private static let rawMapping: [String: AppCategory] = [
        "游戏": .game, "game": .game, "games": .game,
        "影音": .media, "音乐": .media, "视频": .media, "短剧": .media, "music": .media,
        "video": .media, "entertainment": .media,
        "工具": .tool, "tool": .tool, "tools": .tool, "utility": .tool, "utilities": .tool,
        "社交": .social, "social": .social,
        "阅读": .reading, "漫画": .reading, "小说": .reading, "book": .reading, "reading": .reading,
        "签名与容器": .signer, "签名": .signer, "容器": .signer, "侧载": .signer,
        "其他": .other,
    ]

    /// 关键词粗分（源内应用/自动收录用）：顺序即优先级，游戏与签名先判。
    private static let keywordRules: [(AppCategory, [String])] = [
        (.signer, ["签名", "侧载", "安装器", "容器", "巨魔", "越狱", "altstore", "sidestore",
                   "feather", "livecontainer", "trollstore", "lcsign", "sideload", "signer", "jailbreak"]),
        (.game, ["游戏", "模拟器", "emulator", "game", "gaming", "ppsspp", "psp", "gba", "nds",
                 "snes", "retroarch", "minecraft", "原神", "王者荣耀", "和平精英"]),
        (.social, ["社交", "聊天", "微博", "微信", "论坛", "chat", "twitter", "telegram",
                   "discord", "mastodon", "social"]),
        (.reading, ["阅读", "漫画", "小说", "书源", "听书", "manga", "comic", "reader",
                    "novel", "ebook", "aidoku"]),
        (.media, ["影音", "音乐", "视频", "短剧", "播放器", "直播", "番剧", "影视", "听歌",
                  "电台", "抖音", "bilibili", "youtube", "music", "video", "player", "audio",
                  "podcast", "movie", "anime"]),
        (.tool, ["工具", "代理", "虚拟机", "终端", "调试", "定制", "网盘", "下载器", "tool",
                 "utility", "vpn", "proxy", "terminal", "debug", "shell"]),
    ]

    static func classify(raw: String?, name: String, summary: String?, detail: String?) -> AppCategory {
        if let hit = overrides[name.lowercased()] { return hit }
        if let raw, let mapped = rawMapping[raw.lowercased()] { return mapped }
        // 只看名称+简介粗分，长说明里到处是「签名/下载」会误判；没简介才看说明开头
        let detailHead = (summary?.isEmpty ?? true) ? String((detail ?? "").prefix(80)) : ""
        let haystack = [name, summary ?? "", detailHead].joined(separator: " ").lowercased()
        for (category, words) in keywordRules where words.contains(where: { haystack.contains($0) }) {
            return category
        }
        return .other
    }
}

/// 分类筛选（全部 + 七大类）
enum CategoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case game = "游戏"
    case media = "影音"
    case tool = "工具"
    case social = "社交"
    case reading = "阅读"
    case signer = "签名与容器"
    case other = "其他"
    var id: String { rawValue }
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
    /// 解锁信息（源 JSON news/top-level 解析；解锁码本身只存钥匙串，不进此结构/导出）
    var unlockURL: String?
    var payURL: String?
    var unlockKey: String?
    var needsUnlock: Bool?
    var isUnlocked: Bool?
    var unlockedAt: Date?
    var lockedAppCount: Int { apps.filter { $0.locked }.count }
    var showUnlock: Bool { needsUnlock == true || lockedAppCount > 0 }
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

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
