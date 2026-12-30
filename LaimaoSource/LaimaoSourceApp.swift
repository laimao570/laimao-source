import SwiftUI

@main
struct LaimaoSourceApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var downloads = DownloadManager.shared
    @State private var showSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environmentObject(store)
                    .environmentObject(downloads)
                if showSplash && store.splashEnabled {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .preferredColorScheme(colorScheme)
            .task {
                // 刷新走 store 自己的任务，不绑开屏视图生命周期（绑视图会被取消，目录 cancelled）
                store.startInitialRefresh()
                store.startUpdateCheckIfNeeded()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                withAnimation(.easeOut(duration: 0.35)) { showSplash = false }
            }
        }
    }

    private var colorScheme: ColorScheme? {
        switch store.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 开屏：软件源原图图标 + 标题 + 口号（设置里可关）
struct SplashView: View {
    var body: some View {
        ZStack {
            Color.brand.ignoresSafeArea()
            VStack(spacing: 18) {
                AsyncImage(url: AppConfig.coverURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        ZStack {
                            Color.white.opacity(0.15)
                            Image(systemName: "shippingbox.fill")
                                .font(.system(size: 44))
                                .foregroundColor(.white)
                        }
                    }
                }
                .frame(width: 112, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                VStack(spacing: 6) {
                    Text(AppConfig.appName)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                    Text(AppConfig.slogan)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.75))
                }
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedTab = 0
    @State private var showUpdateDetail = false

    var body: some View {
        TabView(selection: $selectedTab) {
            DiscoverView(selectedTab: $selectedTab)
                .tabItem { Label("发现", systemImage: "safari") }
                .tag(0)
            SourcesView()
                .tabItem { Label("软件源", systemImage: "square.stack.3d.up") }
                .tag(1)
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(2)
            FavoritesView()
                .tabItem { Label("收藏", systemImage: "star") }
                .tag(3)
                .badge(store.favoritesWithUpdates.count)
        }
        .tint(.brand)
        .alert(
            "发现新版 \(store.availableUpdate?.version ?? "")",
            isPresented: Binding(
                get: { store.availableUpdate != nil && !showUpdateDetail && !store.updatePresentedInSettings },
                set: { if !$0 && !showUpdateDetail { store.dismissUpdateForThisLaunch() } }
            )
        ) {
            Button("去更新") { showUpdateDetail = true }
            Button("稍后", role: .cancel) { store.dismissUpdateForThisLaunch() }
        } message: {
            Text(updateAlertMessage)
        }
        .sheet(isPresented: $showUpdateDetail, onDismiss: {
            store.dismissUpdateForThisLaunch()
        }) {
            if let update = store.availableUpdate {
                NavigationStack {
                    DetailView(app: update)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showUpdateDetail = false }
                            }
                        }
                }
                .environmentObject(store)
            }
        }
    }

    private var updateAlertMessage: String {
        guard let update = store.availableUpdate else { return "" }
        let notes = update.versionNotes ?? update.versions.first?.notes ?? ""
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = "赖猫软件源 \(update.version ?? "") 已发布，你现在是 \(AppConfig.currentVersion)。"
        return trimmed.isEmpty ? head : head + "\n\n" + String(trimmed.prefix(300))
    }
}
