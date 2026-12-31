import SwiftUI

/// 发现：赖猫精选（预置源条目）+ 开源库热度雷达（双目录合并去重）
/// + 我的软件源（已启用导入源聚合回主页，分页渲染不卡不闪退）
struct DiscoverView: View {
    @EnvironmentObject private var store: AppStore
    @Binding var selectedTab: Int
    @State private var sortMode: SortMode = .recommended
    @State private var category: CategoryFilter = .all
    @State private var showSettings = false
    /// 导入源聚合段：分类过滤+排序结果（后台算好缓存，两万级也不在渲染时算）
    @State private var filteredImported: [CatalogApp] = []
    @State private var importedCounts: [CategoryFilter: Int] = [:]
    /// 精选/雷达过滤排序与分类计数也缓存：旧版在 body 里现算，
    /// store 任何状态变化都重跑，滑动时白白耗主线程
    @State private var filteredFeatured: [CatalogApp] = []
    @State private var filteredRadar: [CatalogApp] = []
    @State private var categoryCounts: [CategoryFilter: Int] = [:]
    /// 分页渲染：先画 60 行，滑到底再加 200
    @State private var visibleImportedCount = 60
    /// 综合推荐洗牌种子：每次下拉刷新换一个，重新随机排序
    @State private var shuffleSeed: UInt64 = UInt64.random(in: 1...UInt64.max)

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    sortPicker
                    CategoryFilterBar(selection: $category, counts: categoryCounts)
                    if let message = store.statusMessage {
                        statusBanner(message)
                    }
                    featuredSection
                    radarSection
                    importedSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 112)  // 悬浮玻璃栏留白
            }
            .ambientPageBackground()
            .dynamicTypeSize(.xSmall ... .xLarge)
            .safeAreaInset(edge: .top) {
                VStack(spacing: 12) {
                    header
                    searchEntry
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .ambientPageBackground()
            }
            .navigationBarHidden(true)
            .navigationDestination(for: CatalogApp.self) { app in
                DetailView(app: app)
            }
            .refreshable { shuffleSeed = UInt64.random(in: 1...UInt64.max); store.startBackgroundRefresh() } // 缓存先显示，后台刷新不转圈等
            .task(id: category.rawValue + "|" + sortMode.rawValue + "|" + String(store.importedApps.count) + "|" + String(store.featuredApps.count) + "|" + String(store.radarApps.count) + "|" + String(store.lastRefreshAt?.timeIntervalSince1970 ?? 0) + "|" + String(shuffleSeed)) {
                await refilterImported()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(store)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AppIconView(urlString: AppConfig.coverURL.absoluteString, name: "赖", size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(AppConfig.appName)
                    .font(.title2)
                    .fontWeight(.bold)
                Text(AppConfig.slogan)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if store.isRefreshing {
                ProgressView()
            }
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundColor(.brand)
            }
            .accessibilityLabel("设置")
        }
    }

    private var searchEntry: some View {
        Button {
            selectedTab = 2
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                Text("搜应用、软件源、GitHub")
                    .foregroundColor(.secondary)
                Spacer()
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .glassSurface(cornerRadius: 12)
        }
        .buttonStyle(.plain)
    }

    private var sortPicker: some View {
        Picker("排序", selection: $sortMode) {
            ForEach(SortMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
            Text(message)
                .font(.caption)
            Spacer()
        }
        .foregroundColor(.orange)
        .padding(12)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }




    /// 导入源聚合段的分类过滤+排序+计数全放后台：
    /// 两万级大源也只在切分类/排序/数据变化时算一次，渲染只画分页那几十行。
    private func refilterImported() async {
        let apps = store.importedApps
        let featured = store.featuredApps
        let radar = store.radarApps
        let filter = category
        let mode = sortMode
        let seed = shuffleSeed
        if mode == .stars { store.ensureRealStars() }
        let result = await Task.detached(priority: .userInitiated) {
            var counts: [CategoryFilter: Int] = [.all: apps.count]
            for app in apps {
                if let f = CategoryFilter(rawValue: app.appCategory.rawValue) {
                    counts[f, default: 0] += 1
                }
            }
            let filtered = filter == .all ? apps : apps.filter { $0.matchesCategory(filter) }
            var totalCounts: [CategoryFilter: Int] = [.all: featured.count + radar.count]
            for app in featured + radar {
                if let f = CategoryFilter(rawValue: app.appCategory.rawValue) {
                    totalCounts[f, default: 0] += 1
                }
            }
            for (f, count) in counts { totalCounts[f, default: 0] += count }
            return (
                AppStore.sortedApps(filtered, by: mode, seed: seed), counts,
                featured.filter { $0.matchesCategory(filter) }, // 赖猫精选不受排序影响，顺序不动
                AppStore.sortedApps(radar.filter { $0.matchesCategory(filter) }, by: mode, seed: seed),
                totalCounts
            )
        }.value
        guard filter == category, mode == sortMode else { return }
        filteredImported = result.0
        importedCounts = result.1
        filteredFeatured = result.2
        filteredRadar = result.3
        categoryCounts = result.4
        visibleImportedCount = 60
    }

    // 分区直接平铺进外层 LazyVStack：旧版每段套 VStack，懒加载失效、
    // 全部行（含聚合段几百行）一次性实例化，是下滑卡顿主因之一
    @ViewBuilder
    private var featuredSection: some View {
            SectionHeader(
                title: "赖猫精选",
                subtitle: store.featuredApps.first?.updatedAt.map { "来自赖猫软件源 · \(Format.date($0) ?? "")更新" }
            )
            if filteredFeatured.isEmpty {
                EmptyHint(
                    icon: "tray",
                    title: store.isRefreshing ? "正在拉取赖猫软件源…" : (category == .all ? "还没有条目" : "精选里没有「\(category.rawValue)」"),
                    message: category == .all ? "下拉刷新，或检查网络后重试。拉取失败时会保留上次缓存。" : "切到「全部」看所有精选，或在雷达里找这一类。"
                )
            } else {
                ForEach(filteredFeatured) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取", trailingFilled: true).equatable()
                    }
                    .buttonStyle(.plain)
                }
            }
    }

    @ViewBuilder
    private var radarSection: some View {
            SectionHeader(title: "开源库热度雷达", subtitle: "赖猫收录 · 已去重")
            if filteredRadar.isEmpty {
                EmptyHint(
                    icon: "antenna.radiowaves.left.and.right",
                    title: store.isRefreshing ? "正在拉取赖猫收录…" : (category == .all ? "雷达暂无条目" : "雷达里没有「\(category.rawValue)」"),
                    message: category == .all ? "赖猫收录的开源应用会出现在这里。" : "这一类暂时没有收录，自动收录会陆续补上；切到「全部」看所有条目。"
                )
            } else {
                ForEach(filteredRadar) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取").equatable()
                    }
                    .buttonStyle(.plain)
                }
            }
    }

    /// 我的软件源：导入并启用的源，其应用聚合回发现页一起逛；
    /// 来源标签标明哪个源，与精选/雷达重复的已去重（目录优先）。
    @ViewBuilder
    private var importedSection: some View {
            SectionHeader(
                title: "我的软件源",
                subtitle: importedSubtitle
            )
            if store.importedSourceNames.isEmpty {
                EmptyHint(
                    icon: "square.stack.3d.up",
                    title: "还没有导入软件源",
                    message: "去「软件源」页粘贴链接导入，导入后它的应用会出现在这里一起逛，分类筛选同样生效。"
                )
            } else if filteredImported.isEmpty {
                EmptyHint(
                    icon: "tray",
                    title: store.isRefreshing ? "正在拉取你的软件源…" : (category == .all ? "导入源暂无应用" : "你的源里没有「\(category.rawValue)」"),
                    message: category == .all ? "下拉刷新拉取一次；拉取失败会保留上次缓存。" : "源内按名称和简介粗分，换个分类或切「全部」看看。"
                )
            } else {
                ForEach(Array(filteredImported.prefix(visibleImportedCount))) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取").equatable()
                    }
                    .buttonStyle(.plain)
                }
                if visibleImportedCount < filteredImported.count {
                    Button("加载更多（已显示 \(visibleImportedCount) / \(filteredImported.count)）") {
                        visibleImportedCount += 60
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .onAppear { visibleImportedCount += 60 }
                }
            }
    }

    private var importedSubtitle: String? {
        guard !store.importedSourceNames.isEmpty else { return nil }
        let names = store.importedSourceNames.joined(separator: "、")
        return "\(names) · \(store.importedApps.count) 个应用"
    }
}
