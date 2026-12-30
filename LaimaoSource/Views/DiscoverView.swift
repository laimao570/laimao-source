import SwiftUI

/// 发现：赖猫精选（预置源条目）+ 开源库热度雷达（双目录合并去重）
struct DiscoverView: View {
    @EnvironmentObject private var store: AppStore
    @Binding var selectedTab: Int
    @State private var sortMode: SortMode = .recommended
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sortPicker
                    if let message = store.statusMessage {
                        statusBanner(message)
                    }
                    featuredSection
                    radarSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color.pageBackground)
            .dynamicTypeSize(.xSmall ... .xLarge)
            .safeAreaInset(edge: .top) {
                VStack(spacing: 12) {
                    header
                    searchEntry
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Color.pageBackground)
            }
            .navigationBarHidden(true)
            .navigationDestination(for: CatalogApp.self) { app in
                DetailView(app: app)
            }
            .refreshable { await store.refreshAll() }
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
            .background(Color.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "赖猫精选",
                subtitle: store.featuredApps.first?.updatedAt.map { "来自赖猫软件源 · \(Format.date($0) ?? "")更新" }
            )
            if store.featuredApps.isEmpty {
                EmptyHint(
                    icon: "tray",
                    title: store.isRefreshing ? "正在拉取赖猫软件源…" : "还没有条目",
                    message: "下拉刷新，或检查网络后重试。拉取失败时会保留上次缓存。"
                )
            } else {
                ForEach(store.sorted(store.featuredApps, by: sortMode)) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取", trailingFilled: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var radarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "开源库热度雷达", subtitle: "双目录合并 · 已去重")
            if store.radarApps.isEmpty {
                EmptyHint(
                    icon: "antenna.radiowaves.left.and.right",
                    title: store.isRefreshing ? "正在拉取双目录…" : "雷达暂无条目",
                    message: "赖猫目录与 Polaris 目录合并后会出现在这里，来源标签会标明出处。"
                )
            } else {
                ForEach(store.sorted(store.radarApps, by: sortMode)) { app in
                    NavigationLink(value: app) {
                        AppRow(app: app, trailingText: "获取")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
