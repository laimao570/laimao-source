import Foundation
import CryptoKit

enum NetError: LocalizedError {
    case badURL(String)
    case http(Int, String)
    case parse(String)
    case rateLimited

    var errorDescription: String? {
        switch self {
        case .badURL(let s): return "链接不合法：\(s)"
        case .http(let code, let host): return "\(host) 返回 HTTP \(code)"
        case .parse(let s): return "解析失败：\(s)"
        case .rateLimited: return "GitHub 接口限流了，可在设置里填 Token 提升限额"
        }
    }
}

struct FetchResult {
    var data: Data
    var etag: String?
    var status: Int
    var latencyMs: Int
    var notModified: Bool { status == 304 }
}

/// 网络层：ETag 条件请求 + 三种源格式容错解析 + GitHub 搜索/Release。
enum Network {
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    /// 错误一律翻成中文给用户看，不把英文 cancelled 原样抛到界面。
    static func chineseMessage(for error: Error) -> String {
        if isCancellation(error) { return "请求被中断" }
        if let netError = error as? NetError { return netError.errorDescription ?? "拉取失败" }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost: return "网络不通，检查连接后重试"
            case .timedOut: return "请求超时，稍后再试"
            case .cannotFindHost, .dnsLookupFailed: return "找不到服务器，稍后再试"
            default: return "网络请求失败（代码 \(urlError.code.rawValue)）"
            }
        }
        return "拉取失败，稍后再试"
    }

    /// 清洗粘贴进来的 Token：去首尾/内部空白换行、去引号、去 Bearer/token 前缀。
    /// 洋洋哥哥令牌是对的却 401，根源就是旧版原样发送，粘贴带空格换行必被拒。
    /// classic（ghp_）与 fine-grained（github_pat_）都走 Bearer，不用区分。
    static func sanitizeToken(_ raw: String?) -> String? {
        guard var s = raw else { return nil }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Bearer ", "bearer ", "token ", "Token "] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`“”‘’ "))
        s = s.components(separatedBy: .whitespacesAndNewlines).joined()
        return s.isEmpty ? nil : s
    }

    static func fetch(url: URL, etag: String? = nil, token: String? = nil, timeout: TimeInterval = 20, headers: [String: String] = [:]) async throws -> FetchResult {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout // 1.1.3：大源（如 N1 12.7MB）手机慢网 20 秒不够，源拉取放宽 60 秒
        request.setValue("LaimaoSource/\(AppConfig.version) (iOS)", forHTTPHeaderField: "User-Agent")
        if url.host == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let token = sanitizeToken(token), url.host == "api.github.com" {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        for (field, value) in headers where !value.isEmpty {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let start = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        let latency = Int(Date().timeIntervalSince(start) * 1000)
        guard let http = response as? HTTPURLResponse else {
            throw NetError.parse("没有收到 HTTP 响应")
        }
        if http.statusCode == 403 || http.statusCode == 429,
           http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            throw NetError.rateLimited
        }
        if http.statusCode == 304 {
            return FetchResult(data: Data(), etag: etag, status: 304, latencyMs: latency)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NetError.http(http.statusCode, url.host ?? url.absoluteString)
        }
        return FetchResult(
            data: data,
            etag: http.value(forHTTPHeaderField: "ETag"),
            status: http.statusCode,
            latencyMs: latency
        )
    }

    // MARK: - 容错取值工具

    static func dict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
    static func array(_ value: Any?) -> [Any]? { value as? [Any] }

    static func str(_ d: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let s = d[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // 嵌套写法：description: {zh-Hans: "…", en: "…"} 或 {text: "…"}
            if let nested = d[key] as? [String: Any] {
                for lang in ["zh-Hans", "zh_CN", "zh", "text", "value", "en"] {
                    if let s = nested[lang] as? String,
                       !s.trimmingCharacters(in: .whitespaces).isEmpty {
                        return s.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                if let s = nested.values.compactMap({ $0 as? String })
                    .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    return s.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if let n = d[key] as? NSNumber, keys.contains("version") {
                return n.stringValue
            }
        }
        return nil
    }

    /// 简介字段全兼容：AltSource 用 localizedDescription，N1 等源把简介
    /// 放在 versionDescription（实测 18849/21204 条），还有 desc/intro 等变体。
    /// 返回 (短简介, 完整说明, 版本说明)；说明与版本说明同文时只留一份。
    static func introFields(_ d: [String: Any]) -> (summary: String?, detail: String?, notes: String?) {
        let detail = str(d, ["localizedDescription", "description", "desc", "intro",
                             "introduction", "detail", "details", "about",
                             "versionDescription", "remark", "info"])
        var summary = str(d, ["subtitle", "summary", "tagline", "shortDescription"])
        if summary == nil, let detail {
            // 没短简介就用说明首行截断，列表行直接能看
            let firstLine = detail.split(separator: "\n").first.map(String.init) ?? detail
            summary = String(firstLine.prefix(120))
        }
        var notes = str(d, ["versionDescription", "releaseNotes", "whatsNew", "changelog"])
        if notes == detail { notes = nil }
        return (summary, detail, notes)
    }

    /// 图标字段全兼容：各源键名五花八门（iconURL/iconUrl/icon/logo/
    /// image/appIcon/avatar 等），还有嵌套 {icon:{url:...}}、数组写法。
    /// 1.0.4 只认 iconURL/iconUrl/icon，冰冷小宅等源图标全变字母牌。
    static let iconKeys = ["iconURL", "iconUrl", "icon_url", "icon", "appIcon",
                           "app_icon", "logo", "logoURL", "logoUrl", "image",
                           "imageURL", "imageUrl", "img", "imgURL", "imgUrl",
                           "avatar", "cover", "thumbnail", "thumb"]
    static func iconField(_ d: [String: Any]) -> String? {
        for key in iconKeys {
            guard let value = d[key] else { continue }
            if let s = value as? String,
               !s.trimmingCharacters(in: .whitespaces).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let nested = value as? [String: Any],
               let s = str(nested, ["url", "URL", "src", "href", "value", "text"]) {
                return s
            }
            if let arr = value as? [Any] {
                for item in arr {
                    if let s = item as? String, !s.isEmpty { return s }
                    if let nested = item as? [String: Any],
                       let s = str(nested, ["url", "URL", "src", "href"]) { return s }
                }
            }
        }
        // versions 里偶尔带图标，兜底
        if let versions = array(d["versions"]) {
            for item in versions {
                if let v = dict(item), let s = iconFieldShallow(v) { return s }
            }
        }
        return nil
    }
    private static func iconFieldShallow(_ d: [String: Any]) -> String? {
        for key in iconKeys {
            if let s = d[key] as? String, !s.isEmpty { return s }
        }
        return nil
    }

    static func int64(_ d: [String: Any], _ keys: [String]) -> Int64? {
        for key in keys {
            if let n = d[key] as? NSNumber { return n.int64Value }
            if let s = d[key] as? String, let v = Int64(s) { return v }
        }
        return nil
    }

    static func int(_ d: [String: Any], _ keys: [String]) -> Int? {
        int64(d, keys).map { Int($0) }
    }

    static func bool(_ d: [String: Any], _ keys: [String]) -> Bool {
        for key in keys {
            if let b = d[key] as? Bool { return b }
            if let n = d[key] as? NSNumber { return n.boolValue }
            if let s = d[key] as? String { return s == "1" || s.lowercased() == "true" }
        }
        return false
    }

    static func date(_ d: [String: Any], _ keys: [String]) -> Date? {
        guard let s = str(d, keys) else { return nil }
        return parseDate(s)
    }

    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        for format in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// 从下载链接里猜 GitHub 仓库 owner/name
    static func repoFromDownloadUrl(_ urlString: String?) -> String? {
        guard let urlString, let url = URL(string: urlString),
              url.host == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])"
    }


    /// 图标修正层：Polaris 目录里个别条目 iconUrl 是作者头像（avatars.githubusercontent.com），
    /// 换成仓库里的真 App 图标；找不到真图标的置空走字母牌，绝不显示作者头像。
    static func fixedIconUrl(name: String, iconUrl: String?) -> String? {
        let overrides: [String: String?] = [
            "piko": "https://raw.githubusercontent.com/NihilDigit/piko/main/iosApp/Piko/Assets.xcassets/AppIcon.appiconset/icon-1024.png",
            "mydouyin": "https://raw.githubusercontent.com/margbug01/MyDouyin/main/internal/app/logo.png",
            "facet": "https://raw.githubusercontent.com/huami1314/Facet/main/Sources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
            "kmusic": nil,
            "bilisponsorblock-ios": nil,
        ]
        if let override = overrides[name.lowercased()] { return override }
        if let iconUrl, iconUrl.contains("avatars.githubusercontent.com") { return nil }
        return iconUrl
    }

    // MARK: - 目录解析（赖猫目录自有格式 / Polaris 目录）

    /// 赖猫目录：顶层数组或 {apps:[...]}，字段 name/bundleId/iconUrl/summary/category/
    /// version/sizeBytes/downloadUrl/repo/updatedAt/stars。
    /// Polaris 目录：条目带 canonicalId/featured/channels[{kind,label,url,version,sizeBytes,lastCheckedAt}]。
    static func parseCatalog(data: Data, origin: CatalogOrigin) throws -> [CatalogApp] {
        let json = try JSONSerialization.jsonObject(with: data)
        let items: [Any]
        if let arr = array(json) {
            items = arr
        } else if let d = dict(json) {
            items = array(d["apps"]) ?? array(d["items"]) ?? array(d["data"]) ?? []
        } else {
            throw NetError.parse("目录不是数组或对象")
        }
        var apps: [CatalogApp] = []
        for item in items {
            guard let d = dict(item), let app = parseCatalogEntry(d, origin: origin) else { continue }
            apps.append(app)
        }
        return apps
    }

    static func parseCatalogEntry(_ d: [String: Any], origin: CatalogOrigin) -> CatalogApp? {
        guard let name = str(d, ["name", "title"]) else { return nil }
        var version = str(d, ["version", "latestVersion"])
        var size = int64(d, ["sizeBytes", "size"])
        var download = str(d, ["downloadUrl", "downloadURL", "url", "ipaUrl"])
        var updated = date(d, ["updatedAt", "lastCheckedAt", "versionDate", "date"])
        // Polaris channels：取第一个带 url 的渠道（优先 kind 含 release/ipa 的）
        if let channels = array(d["channels"]) {
            let channelDicts = channels.compactMap { dict($0) }
            let preferred = channelDicts.first(where: {
                let kind = (str($0, ["kind", "label"]) ?? "").lowercased()
                return (kind.contains("release") || kind.contains("ipa")) && str($0, ["url"]) != nil
            }) ?? channelDicts.first(where: { str($0, ["url"]) != nil })
            if let ch = preferred {
                if download == nil { download = str(ch, ["url"]) }
                if version == nil { version = str(ch, ["version"]) }
                if size == nil { size = int64(ch, ["sizeBytes", "size"]) }
                if updated == nil { updated = date(ch, ["lastCheckedAt", "updatedAt", "date"]) }
            }
        }
        let repo = str(d, ["repo", "repository", "githubRepo"]) ?? repoFromDownloadUrl(download)
        let intro = introFields(d)
        return CatalogApp(
            name: name,
            bundleId: str(d, ["bundleId", "bundleIdentifier", "canonicalId"]),
            iconUrl: fixedIconUrl(name: name, iconUrl: iconField(d)),
            summary: intro.summary,
            detailText: intro.detail,
            category: AppCategory.classify(raw: str(d, ["category", "categories"]), name: name, summary: intro.summary, detail: intro.detail).rawValue,
            version: version,
            sizeBytes: size,
            downloadUrl: download,
            repo: repo,
            updatedAt: updated,
            stars: int(d, ["stars", "stargazersCount", "stargazers_count"]),
            minOS: str(d, ["minOS", "minOSVersion", "minimumOSVersion"]),
            origin: origin,
            featured: bool(d, ["featured"]),
            versionNotes: intro.notes,
            versions: parseVersions(d)
        )
    }

    static func parseVersions(_ d: [String: Any]) -> [AppVersionEntry] {
        guard let arr = array(d["versions"]) else { return [] }
        return arr.compactMap { item in
            guard let v = dict(item), let version = str(v, ["version"]) else { return nil }
            return AppVersionEntry(
                version: version,
                date: date(v, ["date", "versionDate", "updatedAt"]),
                downloadUrl: str(v, ["downloadUrl", "downloadURL", "url"]),
                sizeBytes: int64(v, ["sizeBytes", "size"]),
                minOS: str(v, ["minOSVersion", "minOS", "minimumOSVersion"]),
                notes: str(v, ["localizedDescription", "description", "versionDescription", "desc", "intro", "notes"])
            )
        }
    }

    // MARK: - 软件源解析（AltSource / TeleStore / Polaris JSON 容错）

    struct ParsedSource {
        var name: String?
        var iconUrl: String?
        var apps: [CatalogApp]
        var unlockURL: String?
        var payURL: String?
        var unlockKey: String?
        var needsUnlock: Bool = false
    }

    /// 容错布尔：1/0、"1"/"0"、true/false 都认（加锁字段各源写法不一）
    static func boolField(_ d: [String: Any], _ keys: [String]) -> Bool? {
        for key in keys {
            if let b = d[key] as? Bool { return b }
            if let n = d[key] as? NSNumber { return n.intValue != 0 }
            if let s = d[key] as? String {
                if ["1", "true", "yes"].contains(s.lowercased()) { return true }
                if ["0", "false", "no", ""].contains(s.lowercased()) { return false }
            }
        }
        return nil
    }

    /// 给源链接拼解锁参数（保留已有 query，同名参数覆盖不重复）
    static func urlWithUnlock(_ url: URL, code: String?, udid: String?) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (c.queryItems ?? []).filter { !["code", "unlock", "unlockCode", "udid"].contains($0.name) }
        if let code, !code.isEmpty { items.append(URLQueryItem(name: "code", value: code)) }
        if let udid, !udid.isEmpty { items.append(URLQueryItem(name: "udid", value: udid)) }
        c.queryItems = items.isEmpty ? nil : items
        return c.url ?? url
    }

    /// 向源站授权接口兑换解锁码（全能签/LC 同族协议）：
    /// POST 表单 udid + code 到源 JSON 里 news.url/unlockURL；
    /// 成功返回 {"data": md5(key+udid), "msg": "解锁成功"}，本地验 data 才算真解锁。
    /// 无 key 的源退化为看 msg/状态码。POST 被拒(405)时改 GET query 再试一次。
    static func redeemUnlock(unlockURL: String, code: String, udid: String, key: String?) async throws -> (ok: Bool, message: String) {
        guard let base = URL(string: unlockURL) else { throw NetError.badURL(unlockURL) }
        func attempt(method: String) async throws -> (Int, Data) {
            var url = base
            var request: URLRequest
            if method == "GET" {
                url = urlWithUnlock(base, code: code, udid: udid)
                request = URLRequest(url: url)
            } else {
                request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                let body = "udid=\(udid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? udid)"
                    + "&code=\(code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? code)"
                request.httpBody = Data(body.utf8)
            }
            request.timeoutInterval = 20
            request.setValue("LaimaoSource/\(AppConfig.version) (iOS)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        var (status, data) = try await attempt(method: "POST")
        if status == 405 || status == 404 { (status, data) = try await attempt(method: "GET") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let msg = json.flatMap { str($0, ["msg", "message", "error"]) } ?? ""
        let dataField = json.flatMap { str($0, ["data", "token", "sign"]) } ?? ""
        if let key, !key.isEmpty {
            let expect = Insecure.MD5.hash(data: Data((key + udid).utf8))
                .map { String(format: "%02x", $0) }.joined()
            if dataField.lowercased() == expect {
                return (true, msg.isEmpty ? "解锁成功" : msg)
            }
            return (false, msg.isEmpty ? "解锁失败，检查解锁码是否正确" : msg)
        }
        let codeField = json.flatMap { int($0, ["code", "status"]) }
        let ok = (200..<300).contains(status)
            && (msg.contains("成功") || codeField == 0 || codeField == 200 || !dataField.isEmpty)
            && !msg.contains("不存在") && !msg.contains("失败") && !msg.contains("错误")
        return (ok, msg.isEmpty ? (ok ? "解锁成功" : "解锁失败（HTTP \(status)）") : msg)
    }

    /// 三种格式统一容错：
    /// - AltSource：{name, apps:[{name,bundleIdentifier,iconURL,downloadURL,version,size,versions:[...]}]}
    /// - TeleStore：频道类 JSON，字段命名与 AltSource 相近但可能用 title/icon/url 等别名，顶层也可能是数组
    /// - Polaris JSON：条目带 channels，按目录条目解析
    static func parseSource(data: Data, sourceUrl: String) throws -> ParsedSource {
        let json = try JSONSerialization.jsonObject(with: data)
        var sourceName: String?
        var sourceIcon: String?
        var unlockURL: String?
        var payURL: String?
        var unlockKey: String?
        var needsUnlock = false
        let items: [Any]
        if let arr = array(json) {
            items = arr
        } else if let d = dict(json) {
            sourceName = str(d, ["name", "title", "sourceName"])
            sourceIcon = str(d, ["sourceicon", "sourceIcon", "source_icon"]) ?? iconField(d)
            // 解锁配置：news 对象（全能签/LC 同族）/ news 数组首条 / 顶层字段，三种都认
            let newsDict = dict(d["news"]) ?? array(d["news"])?.first.flatMap { dict($0) }
            for holder in [newsDict, d].compactMap({ $0 }) {
                if unlockURL == nil { unlockURL = str(holder, ["unlockURL", "unlockUrl", "unlock_url", "authURL", "authUrl"]) }
                if payURL == nil { payURL = str(holder, ["payURL", "payUrl", "pay_url", "pay"]) }
                if unlockKey == nil { unlockKey = str(holder, ["key", "unlockKey"]) }
                if boolField(holder, ["isUnlock", "needUnlock", "needsUnlock", "isNeedUnlock"]) == true { needsUnlock = true }
            }
            // news.url 只在带 isUnlock/key 时才是授权接口，避免误认公告链接
            if unlockURL == nil, let newsDict, needsUnlock || unlockKey != nil {
                unlockURL = str(newsDict, ["url"])
            }
            if sourceName == nil, let newsDict { sourceName = str(newsDict, ["title", "name"]) }
            items = array(d["apps"]) ?? array(d["items"]) ?? array(d["data"]) ?? array(d["list"]) ?? []
        } else {
            throw NetError.parse("源内容不是 JSON 对象或数组")
        }
        var apps: [CatalogApp] = []
        for item in items {
            guard let d = dict(item) else { continue }
            // 带 channels 的按 Polaris 目录条目解析，再改来源标注
            if d["channels"] != nil, var app = parseCatalogEntry(d, origin: .source) {
                app.sourceName = sourceName
                app.sourceUrl = sourceUrl
                apps.append(app)
                continue
            }
            guard let name = str(d, ["name", "title", "appName"]) else { continue }
            let versions = parseVersions(d)
            let latest = versions.first
            let download = str(d, ["downloadURL", "downloadUrl", "ipaUrl", "url"]) ?? latest?.downloadUrl
            var intro = introFields(d)
            if intro.detail == nil { intro.detail = latest?.notes }
            if intro.summary == nil, let detail = intro.detail {
                intro.summary = String((detail.split(separator: "\n").first.map(String.init) ?? detail).prefix(120))
            }
            let app = CatalogApp(
                name: name,
                bundleId: str(d, ["bundleIdentifier", "bundleId", "bundle_id", "packageName"]),
                iconUrl: fixedIconUrl(name: name, iconUrl: iconField(d)),
                summary: intro.summary,
                detailText: intro.detail,
                category: AppCategory.classify(raw: str(d, ["category"]), name: name, summary: intro.summary, detail: intro.detail).rawValue,
                version: str(d, ["version"]) ?? latest?.version,
                sizeBytes: int64(d, ["size", "sizeBytes"]) ?? latest?.sizeBytes,
                downloadUrl: download,
                repo: str(d, ["repo"]) ?? repoFromDownloadUrl(download),
                updatedAt: date(d, ["versionDate", "updatedAt", "date"]) ?? latest?.date,
                stars: int(d, ["stars"]),
                minOS: str(d, ["minOSVersion", "minOS", "minimumOSVersion"]) ?? latest?.minOS,
                origin: .source,
                sourceName: sourceName,
                sourceUrl: sourceUrl,
                versionNotes: intro.notes,
                versions: versions,
                isLocked: boolField(d, ["isNeedlock", "isNeedLock", "needLock", "lock", "isLocked", "locked"])
            )
            apps.append(app)
        }
        if apps.isEmpty {
            throw NetError.parse("没解析出应用，确认链接是 AltSource / TeleStore / Polaris JSON 源")
        }
        // 大源（两万级）常无 bundleId、同名条目很多：id 必须唯一，
        // 否则 ForEach 重复 id 会导致列表崩溃闪退；同时裁剪长文案省内存
        var seenIds = Set<String>()
        for index in apps.indices {
            if seenIds.contains(apps[index].id) {
                apps[index].id += "#\(index)"
            }
            seenIds.insert(apps[index].id)
            // 简介保留完整信息量（LCSign 同款），只对极长文案封顶省内存
            if let detail = apps[index].detailText, detail.count > 2000 {
                apps[index].detailText = String(detail.prefix(2000))
            }
            if let notes = apps[index].versionNotes, notes.count > 2000 {
                apps[index].versionNotes = String(notes.prefix(2000))
            }
            if let summary = apps[index].summary, summary.count > 160 {
                apps[index].summary = String(summary.prefix(160))
            }
            if apps[index].versions.count > 3 {
                apps[index].versions = Array(apps[index].versions.prefix(3))
            }
            apps[index].iconUrl = resolveRelative(apps[index].iconUrl, base: sourceUrl)
            apps[index].downloadUrl = resolveRelative(apps[index].downloadUrl, base: sourceUrl)
        }
        if apps.contains(where: { $0.locked }) { needsUnlock = true }
        return ParsedSource(name: sourceName, iconUrl: resolveRelative(sourceIcon, base: sourceUrl), apps: apps,
                            unlockURL: resolveRelative(unlockURL, base: sourceUrl),
                            payURL: resolveRelative(payURL, base: sourceUrl),
                            unlockKey: unlockKey, needsUnlock: needsUnlock)
    }

    /// 相对链接按源地址补全（大源里图标/下载常是相对路径）
    static func resolveRelative(_ value: String?, base: String) -> String? {
        guard var value, !value.isEmpty else { return value }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // 协议相对 //cdn.example.com/icon.png：按源协议补，默认 https
        if value.hasPrefix("//") {
            let scheme = URL(string: base)?.scheme ?? "https"
            value = scheme + ":" + value
        }
        // 空格/中文等未编码字符会让 URL(string:) 直接 nil、图标静默变字母牌
        if URL(string: value) == nil,
           let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            value = encoded
        }
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return value }
        guard let baseURL = URL(string: base),
              let resolved = URL(string: value, relativeTo: baseURL) else { return value }
        return resolved.absoluteString
    }

    // MARK: - GitHub

    struct RateLimit { var remaining: Int; var limit: Int; var reset: Date? }
    static func fetchRateLimit(token: String?) async throws -> RateLimit {
        let url = URL(string: "https://api.github.com/rate_limit")!
        let result = try await fetch(url: url, token: token)
        let json = try JSONSerialization.jsonObject(with: result.data)
        guard let d = dict(json), let core = dict(dict(d["resources"])?["core"]) ?? dict(d["rate"]) else {
            throw NetError.parse("配额返回格式不对")
        }
        let resetTs = int64(core, ["reset"])
        return RateLimit(remaining: int(core, ["remaining"]) ?? 0,
                         limit: int(core, ["limit"]) ?? 0,
                         reset: resetTs.map { Date(timeIntervalSince1970: TimeInterval($0)) })
    }

    static func searchGitHub(query: String, token: String?) async throws -> [CatalogApp] {
        var components = URLComponents(string: "https://api.github.com/search/repositories")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "sort", value: "stars"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: "20"),
        ]
        guard let url = components.url else { throw NetError.badURL(query) }
        let result = try await fetch(url: url, token: token)
        let json = try JSONSerialization.jsonObject(with: result.data)
        guard let d = dict(json), let items = array(d["items"]) else {
            throw NetError.parse("GitHub 搜索返回格式不对")
        }
        return items.compactMap { item in
            guard let r = dict(item), let fullName = str(r, ["full_name"]) else { return nil }
            let owner = dict(r["owner"])
            return CatalogApp(
                name: str(r, ["name"]) ?? fullName,
                iconUrl: owner.flatMap { str($0, ["avatar_url"]) },
                summary: str(r, ["description"]),
                category: AppCategory.classify(raw: nil, name: str(r, ["name"]) ?? fullName, summary: str(r, ["description"]), detail: (array(r["topics"]) ?? []).compactMap { $0 as? String }.joined(separator: " ")).rawValue,
                repo: fullName,
                updatedAt: date(r, ["pushed_at", "updated_at"]),
                stars: int(r, ["stargazers_count"]),
                origin: .github
            )
        }
    }

    struct ReleaseInfo {
        var version: String?
        var sizeBytes: Int64?
        var downloadUrl: String?
        var publishedAt: Date?
        var notes: String?
        var etag: String?
        var notModified: Bool
    }

    /// 查仓库实际星标数：GitHub owner/name；Gitee 用 "gitee:owner/name"。
    static func fetchRepoStars(repo: String, token: String?) async -> Int? {
        let urlString: String
        var useToken = token
        if repo.hasPrefix("gitee:") {
            urlString = "https://gitee.com/api/v5/repos/" + String(repo.dropFirst(6))
            useToken = nil
        } else {
            urlString = "https://api.github.com/repos/" + repo
        }
        guard let url = URL(string: urlString),
              let result = try? await fetch(url: url, token: useToken),
              let json = try? JSONSerialization.jsonObject(with: result.data),
              let d = dict(json) else { return nil }
        return int(d, ["stargazers_count", "stars_count"])
    }

    /// 查仓库最新 Release 的 IPA asset（追更核对 / 详情补全用，带 ETag）。
    static func fetchLatestRelease(repo: String, etag: String?, token: String?) async throws -> ReleaseInfo {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw NetError.badURL(repo)
        }
        let result = try await fetch(url: url, etag: etag, token: token)
        if result.notModified {
            return ReleaseInfo(etag: etag, notModified: true)
        }
        let json = try JSONSerialization.jsonObject(with: result.data)
        guard let d = dict(json) else { throw NetError.parse("Release 返回格式不对") }
        let assets = (array(d["assets"]) ?? []).compactMap { dict($0) }
        let ipaAssets = assets.filter {
            (str($0, ["name"]) ?? "").lowercased().hasSuffix(".ipa")
        }
        let asset = ipaAssets.first
        var tag = str(d, ["tag_name", "name"])
        if let t = tag, t.hasPrefix("v") || t.hasPrefix("V") {
            tag = String(t.dropFirst())
        }
        return ReleaseInfo(
            version: tag,
            sizeBytes: asset.flatMap { int64($0, ["size"]) },
            downloadUrl: asset.flatMap { str($0, ["browser_download_url"]) },
            publishedAt: date(d, ["published_at", "created_at"]),
            notes: str(d, ["body"]),
            etag: result.etag,
            notModified: false
        )
    }
}
