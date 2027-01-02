import Foundation

/// 网站自动导入（1.1.5）：输入任意应用站网址（如 cocoios.com），
/// 自动识别站点结构并解析出应用列表，勾选后导入本地（手动录入池）。
/// 识别顺序：AltSource/TeleStore/Polaris JSON → 通用 apps.json 类清单
/// → 常见 JSON 接口探活（/apps.json 等，JS 站点如 Coco）→ HTML 列表/IPA 链接。
/// 无直链的网盘分享页如实标注「网盘页」，不冒充 IPA 直链，默认不勾选。
enum WebsiteLinkKind: String, Hashable {
    case ipa = "IPA直链"
    case tipa = "TrollStore专用"
    case netdisk = "网盘页·无直链"
    case unknown = "链接待确认"
}

struct WebsiteCandidate: Identifiable, Hashable {
    var app: CatalogApp
    var kind: WebsiteLinkKind
    var isDuplicate: Bool = false
    var id: String { app.id + "|" + (app.downloadUrl ?? "") }
    /// 默认勾选：有直链且不重复
    var defaultSelected: Bool { !isDuplicate && (kind == .ipa || kind == .tipa) }
}

struct WebsiteScanResult {
    var siteName: String
    var formatLabel: String
    var candidates: [WebsiteCandidate]
    var directCount: Int { candidates.filter { $0.kind == .ipa || $0.kind == .tipa }.count }
    var netdiskCount: Int { candidates.filter { $0.kind == .netdisk }.count }
    var duplicateCount: Int { candidates.filter { $0.isDuplicate }.count }
}

enum WebsiteImporter {
    private static let netdiskHosts = ["drive.uc.cn", "pan.baidu.com", "www.123pan.com",
                                       "123pan.com", "www.alipan.com", "aliyundrive.com",
                                       "pan.quark.cn", "cloud.189.cn", "lanzou", "cowtransfer.com"]
    private static let probePaths = ["/apps.json", "/source.json", "/altstore.json",
                                     "/api/apps", "/api/apps.json", "/data/apps.json", "/list.json"]

    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let host = url.host, host.contains(".") else { return nil }
        return url
    }

    static func kind(of downloadUrl: String?) -> WebsiteLinkKind {
        guard let s = downloadUrl?.lowercased(), !s.isEmpty else { return .unknown }
        let path = URL(string: s)?.path.lowercased() ?? s
        if path.hasSuffix(".ipa") { return .ipa }
        if path.hasSuffix(".tipa") { return .tipa }
        if netdiskHosts.contains(where: { s.contains($0) }) { return .netdisk }
        // Coco 类站点：清单无直链，下载走 /api/go?app=<id> 跳网盘分享页（实测 264/264）
        if s.contains("/api/go?") || s.contains("/api/go/") { return .netdisk }
        return .unknown
    }

    /// 扫描网站：existingKeys 为本地已有去重键（bundle/repo/name/下载链接）
    static func scan(urlString: String, existingKeys: Set<String>) async throws -> WebsiteScanResult {
        guard let url = normalize(urlString) else { throw NetError.badURL(urlString) }
        let host = url.host ?? "网站"
        let fetched = try await fetchPage(url)
        if let result = parseJSON(data: fetched, base: url, host: host) {
            return finish(result, existingKeys: existingKeys)
        }
        // HTML / JS 站点：先探常见 JSON 清单接口（Coco 即 /apps.json）
        if let root = rootURL(url) {
            for path in probePaths {
                guard let probe = URL(string: path, relativeTo: root)?.absoluteURL,
                      probe != url,
                      let data = try? await fetchPage(probe),
                      let result = parseJSON(data: data, base: probe, host: host),
                      !result.candidates.isEmpty else { continue }
                return finish(result, existingKeys: existingKeys)
            }
        }
        let html = String(data: fetched, encoding: .utf8) ?? ""
        let candidates = parseHTML(html: html, base: url, host: host)
        guard !candidates.isEmpty else {
            throw NetError.parse("没识别出应用：这个网站没有公开的 JSON 清单，页面里也没有 IPA 链接")
        }
        return finish(WebsiteScanResult(siteName: host, formatLabel: "HTML 页面列表", candidates: candidates),
                      existingKeys: existingKeys)
    }

    private static func rootURL(_ url: URL) -> URL? {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.path = "/"; c?.query = nil; c?.fragment = nil
        return c?.url
    }

    private static func fetchPage(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/json,*/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NetError.parse("没有收到 HTTP 响应") }
        guard (200..<300).contains(http.statusCode) else {
            throw NetError.http(http.statusCode, url.host ?? url.absoluteString)
        }
        return data
    }

    // MARK: - JSON 识别

    private static func parseJSON(data: Data, base: URL, host: String) -> WebsiteScanResult? {
        // 先按标准源格式解析（AltSource/TeleStore/Polaris）
        if let parsed = try? Network.parseSource(data: data, sourceUrl: base.absoluteString) {
            let candidates = parsed.apps.map { makeCandidate($0, host: host) }
            return WebsiteScanResult(siteName: parsed.name ?? host,
                                     formatLabel: "软件源 JSON", candidates: candidates)
        }
        // 通用清单（如 Coco apps.json）：递归找「对象数组」，字段名容错
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var best: [[String: Any]] = []
        func walk(_ value: Any) {
            if let arr = value as? [Any] {
                let dicts = arr.compactMap { $0 as? [String: Any] }
                let named = dicts.filter { Network.str($0, ["name", "title", "appName"]) != nil }
                if named.count > best.count { best = named }
                arr.forEach(walk)
            } else if let dict = value as? [String: Any] {
                dict.values.forEach(walk)
            }
        }
        walk(json)
        guard best.count >= 2 else { return nil }
        let apps: [CatalogApp] = best.compactMap { d in
            guard let name = Network.str(d, ["name", "title", "appName"]) else { return nil }
            var download = Network.str(d, ["downloadURL", "downloadUrl", "ipaUrl", "ipa",
                                           "url", "link", "href", "download", "fileUrl"])
            if download == nil, let itemId = Network.str(d, ["id", "slug"]),
               let root = rootURL(base) {
                // 清单只有 id（如 Coco apps.json）：下载入口约定 /api/go?app=<id>，标注网盘页
                download = root.absoluteString + "api/go?app="
                    + (itemId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? itemId)
            }
            let summary = Network.str(d, ["summary", "desc", "description", "intro", "subtitle", "category"])
            return CatalogApp(
                name: name,
                bundleId: Network.str(d, ["bundleIdentifier", "bundleId", "bundle_id", "packageName"]),
                iconUrl: Network.resolveRelative(Network.iconField(d), base: base.absoluteString),
                summary: summary,
                category: AppCategory.classify(raw: Network.str(d, ["category", "type"]),
                                               name: name, summary: summary, detail: nil).rawValue,
                version: Network.str(d, ["version", "ver", "versionName"]),
                sizeBytes: Network.int64(d, ["size", "sizeBytes", "fileSize"]),
                downloadUrl: Network.resolveRelative(download, base: base.absoluteString),
                repo: Network.repoFromDownloadUrl(download),
                origin: .manual, sourceName: "网站导入·\(host)", sourceUrl: base.absoluteString)
        }
        guard !apps.isEmpty else { return nil }
        return WebsiteScanResult(siteName: host, formatLabel: "网站应用清单 JSON",
                                 candidates: apps.map { makeCandidate($0, host: host) })
    }

    // MARK: - HTML 识别

    private static func parseHTML(html: String, base: URL, host: String) -> [WebsiteCandidate] {
        // 图标：alt=应用名 的 img 先建索引，列表行按名称配图
        var iconsByAlt: [String: String] = [:]
        for tag in matches(#"<img[^>]+>"#, in: html) {
            if let alt = attr("alt", in: tag), let src = attr("src", in: tag), !alt.isEmpty {
                iconsByAlt[alt.lowercased()] = Network.resolveRelative(src, base: base.absoluteString)
            }
        }
        var seen = Set<String>()
        var candidates: [WebsiteCandidate] = []
        // 锚点：href 指向 .ipa/.tipa 或网盘页，锚文本/邻近标题作名称
        for m in matchesWithGroups(#"<a[^>]+href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, in: html) {
            guard m.count == 3 else { continue }
            let href = decodeEntities(m[1])
            let kind = kind(of: href)
            guard kind != .unknown else { continue }
            let absolute = Network.resolveRelative(href, base: base.absoluteString) ?? href
            guard seen.insert(absolute).inserted else { continue }
            var name = stripTags(m[2]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty || ["下载", "download", "获取", "安装"].contains(name.lowercased()) {
                name = nameFromFileName(absolute)
            }
            let app = CatalogApp(name: name, iconUrl: iconsByAlt[name.lowercased()],
                                 downloadUrl: absolute, repo: Network.repoFromDownloadUrl(absolute),
                                 origin: .manual, sourceName: "网站导入·\(host)",
                                 sourceUrl: base.absoluteString)
            candidates.append(makeCandidate(app, host: host))
        }
        // 页面脚本里裸露的 IPA 直链兜底
        for link in matches(#"https?://[^\s"'<>]+\.(?:ipa|tipa)(?:\?[^\s"'<>]*)?"#, in: html) {
            guard seen.insert(link).inserted else { continue }
            let app = CatalogApp(name: nameFromFileName(link), downloadUrl: link,
                                 repo: Network.repoFromDownloadUrl(link),
                                 origin: .manual, sourceName: "网站导入·\(host)",
                                 sourceUrl: base.absoluteString)
            candidates.append(makeCandidate(app, host: host))
        }
        return candidates
    }

    // MARK: - 工具

    private static func makeCandidate(_ app: CatalogApp, host: String) -> WebsiteCandidate {
        var app = app
        app.origin = .manual
        if app.sourceName == nil { app.sourceName = "网站导入·\(host)" }
        let kind = kind(of: app.downloadUrl)
        if kind == .tipa, !app.name.contains("TrollStore") {
            app.name += "（TrollStore专用）"
            app.id += "|tipa"
        }
        return WebsiteCandidate(app: app, kind: kind)
    }

    private static func finish(_ result: WebsiteScanResult, existingKeys: Set<String>) -> WebsiteScanResult {
        var result = result
        var seen = existingKeys
        result.candidates = result.candidates.map { candidate in
            var candidate = candidate
            let keys = candidate.app.dedupKeys + ["url:" + (candidate.app.downloadUrl ?? "")]
            candidate.isDuplicate = keys.contains { seen.contains($0) }
            seen.formUnion(keys)
            return candidate
        }
        // 直链在前、网盘页靠后，重复沉底
        result.candidates.sort {
            ($0.isDuplicate ? 1 : 0, $0.kind == .netdisk ? 1 : 0, $0.app.name)
                < ($1.isDuplicate ? 1 : 0, $1.kind == .netdisk ? 1 : 0, $1.app.name)
        }
        return result
    }

    private static func nameFromFileName(_ urlString: String) -> String {
        let file = URL(string: urlString)?.lastPathComponent ?? urlString
        let stem = (file as NSString).deletingPathExtension
        let cleaned = stem.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "未命名应用" : cleaned
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static func matchesWithGroups(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).map { match in
            (0..<match.numberOfRanges).map { i in
                Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    private static func attr(_ name: String, in tag: String) -> String? {
        matchesWithGroups("\(name)\\s*=\\s*[\"']([^\"']*)[\"']", in: tag).first?[1]
    }

    private static func stripTags(_ html: String) -> String {
        decodeEntities(html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
