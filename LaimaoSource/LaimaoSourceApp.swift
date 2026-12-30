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
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                DiscoverView(selectedTab: $selectedTab)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(0)
                SourcesView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(1)
                SearchView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(2)
                FavoritesView()
                    .toolbar(.hidden, for: .tabBar)
                    .tag(3)
            }
            .tint(.brand)
            // 悬浮功能区（洋洋哥哥 1.0.7 定）：液态玻璃胶囊浮在内容上，
            // 内容从胶囊下透出；推入详情页时隐藏，不遮底部转签区
            if store.floatingBarHiddenCount == 0 {
                FloatingTabBar(selectedTab: $selectedTab,
                               favoritesBadge: store.favoritesWithUpdates.count)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.floatingBarHiddenCount)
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

/// 悬浮玻璃功能区：发现/软件源/搜索/收藏，选中态品牌色玻璃胶囊，
/// 按下缩放反馈（button-states active 态），点击区整格 ≥44pt。
struct FloatingTabBar: View {
    @Binding var selectedTab: Int
    var favoritesBadge: Int

    private let tabs: [(title: String, icon: String)] = [
        ("发现", "safari"),
        ("软件源", "square.stack.3d.up"),
        ("搜索", "magnifyingglass"),
        ("收藏", "star"),
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs.indices, id: \.self) { index in
                tabButton(index)
            }
        }
        .padding(6)
        .floatingGlassCapsule()
    }

    private func tabButton(_ index: Int) -> some View {
        let selected = selectedTab == index
        return Button {
            if selectedTab != index {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    selectedTab = index
                }
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: selected ? filledIcon(index) : tabs[index].icon)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                Text(tabs[index].title)
                    .font(.caption2)
                    .fontWeight(selected ? .semibold : .regular)
            }
            .foregroundColor(selected ? .white : .primary.opacity(0.72))
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                if selected {
                    Capsule().fill(LinearGradient(
                        colors: [Color.brand.opacity(0.92), Color.brand.opacity(0.78)],
                        startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.85), Color.white.opacity(0.25)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1))
                }
            }
            .overlay(alignment: .topTrailing) {
                if index == 3, favoritesBadge > 0 {
                    Text("\(favoritesBadge)")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.red))
                        .offset(x: -10, y: 4)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(tabs[index].title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func filledIcon(_ index: Int) -> String {
        switch index {
        case 0: return "safari.fill"
        case 1: return "square.stack.3d.up.fill"
        case 3: return "star.fill"
        default: return tabs[index].icon
        }
    }
}

/// 按下缩放 0.96，松手回弹（active 态立刻可见，不等动作完成）
struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
