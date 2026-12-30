import SwiftUI

/// 收藏追更：新版置顶更新清单 + 标记已更 / 跳过此版 / 暂停追踪
struct FavoritesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager
    @State private var shareFileURL: URL?
    @State private var sharingRecordUrl: String?
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("收藏")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        Text("收藏即追更 · 打开 App 自动核对新版")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 8)

                    if !downloads.records.isEmpty {
                        downloadedSection
                    }

                    if store.favorites.isEmpty {
                        EmptyHint(
                            icon: "star",
                            title: "还没有收藏",
                            message: "在应用详情右上角点星标收藏，之后有新版会自动出现在这里置顶提醒。"
                        )
                    } else {
                        if !store.favoritesWithUpdates.isEmpty {
                            updateSection
                        }
                        myFavoritesSection
                    }

                    Text("追更用 ETag 条件请求，源没变就不重复下载。")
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
            .refreshable { await store.refreshAll() }
            .sheet(item: $shareFileURL) { url in
                ShareSheet(items: [url]) { completed in
                    handleShareCompleted(completed)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.caption)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 16)
                }
            }
        }
    }

    /// 已下载分区：进行中/暂停/完成都在这管理，完成后转签/分享/删除
    @ViewBuilder
    private var downloadedSection: some View {
            SectionHeader(title: "已下载", subtitle: "\(downloads.records.count) 个")
            ForEach(downloads.records) { record in
                // 默认分享本机 IPA 文件给 LCSign 本地导入，不走 URL 直连
                DownloadRow(record: record) {
                    sharingRecordUrl = record.url
                    shareFileURL = downloads.fileURL(for: record)
                }
            }
    }

    /// 分享转签结束：与详情页一致，设置开着就自动清理本地 IPA 并提示。
    private func handleShareCompleted(_ completed: Bool) {
        guard let recordUrl = sharingRecordUrl else { return }
        sharingRecordUrl = nil
        guard completed else {
            showToast("未分享，本地包已保留")
            return
        }
        guard store.deleteAfterTransfer,
              let record = downloads.record(forUrl: recordUrl) else {
            showToast("已分享，本地包保留在「已下载」")
            return
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await MainActor.run {
                downloads.remove(record)
                showToast("已转签，本地包已自动清理")
            }
        }
    }

    private func showToast(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            withAnimation { if toast == message { toast = nil } }
        }
    }

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.favoritesWithUpdates) { favorite in
                updateCard(favorite)
            }
        }
    }

    private func updateCard(_ favorite: Favorite) -> some View {
        let latest = store.latestForFavorite(favorite)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("有新版本")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                Text(store.isRefreshing ? "正在核对…" : "刚刚核对")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.7))
            }
            HStack(spacing: 12) {
                AppIconView(urlString: latest.iconUrl, name: latest.name, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(latest.name)
                        .font(.headline)
                    Text("已装 \(favorite.knownVersion ?? "未知") → 新版 \(latest.version ?? "未知")")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                }
                Spacer()
                NavigationLink(value: latest) {
                    Text("更新")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.brand)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Color.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 18) {
                Button("标记已更") { store.markFavoriteUpdated(id: favorite.id) }
                Button("跳过此版") { store.skipFavoriteVersion(id: favorite.id) }
                Button("暂停追踪") { store.setFavoritePaused(id: favorite.id, paused: true) }
                Spacer()
            }
            .font(.subheadline)
            .foregroundColor(.white.opacity(0.9))
        }
        .foregroundColor(.white)
        .padding(16)
        .background(Color.brand)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var myFavoritesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "我的收藏", subtitle: "\(store.favorites.count) 个")
            ForEach(store.favorites) { favorite in
                let latest = store.latestForFavorite(favorite)
                NavigationLink(value: latest) {
                    AppRow(
                        app: latest,
                        trailingText: statusText(favorite),
                        trailingFilled: store.favoriteHasUpdate(favorite)
                    ).equatable()
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if favorite.paused {
                        Button("恢复追踪") { store.setFavoritePaused(id: favorite.id, paused: false) }
                    } else {
                        Button("暂停追踪") { store.setFavoritePaused(id: favorite.id, paused: true) }
                    }
                    if store.favoriteHasUpdate(favorite) {
                        Button("标记已更") { store.markFavoriteUpdated(id: favorite.id) }
                        Button("跳过此版") { store.skipFavoriteVersion(id: favorite.id) }
                    }
                    Button("取消收藏", role: .destructive) { store.removeFavorite(id: favorite.id) }
                }
            }
        }
    }

    private func statusText(_ favorite: Favorite) -> String {
        if favorite.paused { return "已暂停" }
        if store.favoriteHasUpdate(favorite) { return "更新" }
        return "已最新"
    }
}
