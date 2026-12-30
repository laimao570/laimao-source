import SwiftUI

/// 搜索：收藏 / 软件源 / 开源库分组 + 中文场景词映射 + GitHub 兜底
struct SearchView: View {
    @EnvironmentObject private var store: AppStore
    @State private var query = ""
    @State private var category: CategoryFilter = .all
    @State private var githubResults: [CatalogApp] = []
    @State private var githubState: GitHubState = .idle

    enum GitHubState: Equatable {
        case idle, loading, done, failed(String)
    }

    /// 中文场景词 → 匹配词（分类/简介/名称里找）
    static let sceneKeywords: [String: [String]] = [
        "听歌": ["音乐", "music", "歌", "播放器", "melody", "audio"],
        "音乐": ["音乐", "music", "歌", "melody"],
        "短剧": ["短剧", "drama", "红果", "剧"],
        "看剧": ["短剧", "drama", "视频", "video"],
        "视频": ["视频", "video", "短剧", "播放"],
        "去广告": ["去广告", "广告", "adblock", "拦截"],
        "漫画": ["漫画", "comic", "manga", "阅读"],
        "小说": ["小说", "阅读", "reader", "书"],
        "签名": ["签名", "sign", "侧载", "安装器"],
        "侧载": ["侧载", "签名", "sign", "源"],
        "下载": ["下载", "download"],
        "聊天": ["聊天", "chat", "消息"],
        "工具": ["工具", "tool", "utility"],
        "游戏": ["游戏", "game", "模拟器", "emulator"],
        "社交": ["社交", "聊天", "chat", "social"],
        "阅读": ["阅读", "漫画", "小说", "reader"],
    ]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchTerms: [String] {
        guard !trimmedQuery.isEmpty else { return [] }
        var terms = [trimmedQuery.lowercased()]
        for (scene, mapped) in Self.sceneKeywords where trimmedQuery.contains(scene) {
            terms.append(contentsOf: mapped.map { $0.lowercased() })
        }
        return terms
    }

    private func matches(_ app: CatalogApp) -> Bool {
        let haystack = [app.name, app.summary ?? "", app.category ?? "", app.repo ?? "", app.bundleId ?? ""]
            .joined(separator: " ")
            .lowercased()
        return searchTerms.contains { haystack.contains($0) }
    }

    // 搜索结果节流计算：输入停 300ms 后后台过滤，每区最多 60 条，
    // 大源两万条也不会每敲一个字卡一次
    @State private var favoriteResults: [CatalogApp] = []
    @State private var sourceResults: [CatalogApp] = []
    @State private var catalogResults: [CatalogApp] = []

    private func recomputeResults() async {
        let terms = searchTerms
        let filter = category
        guard !terms.isEmpty || filter != .all else {
            favoriteResults = []; sourceResults = []; catalogResults = []
            return
        }
        let favorites = store.favorites.map { store.latestForFavorite($0) }
        let sourceApps = store.enabledSourceApps
        let catalogApps = store.mergedCatalogApps
        let scene = Self.sceneKeywords
        let result = await Task.detached(priority: .userInitiated) {
            func hit(_ app: CatalogApp) -> Bool {
                guard app.matchesCategory(filter) else { return false }
                if terms.isEmpty { return true }
                let haystack = [app.name, app.summary ?? "", app.appCategory.rawValue, app.repo ?? "", app.bundleId ?? ""]
                    .joined(separator: " ").lowercased()
                return terms.contains { haystack.contains($0) }
            }
            _ = scene
            return (
                Array(favorites.filter(hit).prefix(60)),
                Array(sourceApps.filter(hit).prefix(60)),
                Array(catalogApps.filter(hit).prefix(60))
            )
        }.value
        guard terms == searchTerms, filter == category else { return }
        favoriteResults = result.0
        sourceResults = result.1
        catalogResults = result.2
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text("搜索")
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .padding(.top, 8)
                    searchField
                    CategoryFilterBar(selection: $category)
                    chips
                    if trimmedQuery.isEmpty && category == .all {
                        EmptyHint(
                            icon: "magnifyingglass",
                            title: "搜收藏、软件源和开源库",
                            message: "中文场景词也能命中，比如「听歌」「短剧」「去广告」；也可以直接点上方分类逛，比如「游戏」。本地没找到可切 GitHub 全网搜。"
                        )
                    } else {
                        resultSection(title: "收藏", apps: favoriteResults)
                        resultSection(title: "软件源", apps: sourceResults)
                        resultSection(title: "开源库", apps: catalogResults, subtitle: "按相关度")
                        if !trimmedQuery.isEmpty { githubCard }
                        if !githubResults.isEmpty {
                            resultSection(title: "GitHub 全网", apps: githubResults, subtitle: "按星标")
                        }
                    }
                    Text("中文场景词也能命中英文开源应用；GitHub 搜索直连官方接口，可选填 Token 提升限额。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color.pageBackground)
            .navigationBarHidden(true)
            .navigationDestination(for: CatalogApp.self) { app in
                DetailView(app: app)
            }
            .onChange(of: query) { _ in
                githubResults = []
                githubState = .idle
            }
            // 导入源应用数也进 id：刚导入大源回来搜索，结果立刻包含导入源应用
            .task(id: query + "|" + category.rawValue + "|" + String(store.enabledSourceApps.count)) {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await recomputeResults()
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("听歌、短剧、应用名、仓库名…", text: $query)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel("清空")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.brand.opacity(0.35), lineWidth: 1)
        )
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["听歌", "短剧", "去广告", "漫画", "签名"], id: \.self) { chip in
                    Button(chip) { query = chip }
                        .font(.subheadline)
                        .foregroundColor(query == chip ? .white : .primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(query == chip ? Color.brand : Color.cardBackground)
                        .clipShape(Capsule())
                }
            }
        }
    }

    @ViewBuilder
    private func resultSection(title: String, apps: [CatalogApp], subtitle: String? = nil) -> some View {
        if !apps.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: title, subtitle: subtitle ?? "\(apps.count) 个结果")
                ForEach(apps) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var githubCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary)
                    .frame(width: 46, height: 46)
                Text("GH")
                    .font(.headline)
                    .foregroundColor(Color(.systemBackground))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("本地没找到？")
                    .font(.headline)
                Text("切到 GitHub 全网搜索开源仓库")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                if case .failed(let message) = githubState {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.red)
                }
                if case .done = githubState, githubResults.isEmpty {
                    Text("GitHub 上也没搜到相关仓库")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            if githubState == .loading {
                ProgressView()
            } else {
                Button("去搜索") { searchGitHub() }
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.brand)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.brand.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func searchGitHub() {
        githubState = .loading
        let q = trimmedQuery
        Task {
            do {
                githubResults = try await store.searchGitHub(query: q)
                githubState = .done
            } catch {
                githubResults = []
                githubState = .failed(Network.chineseMessage(for: error))
            }
        }
    }
}
