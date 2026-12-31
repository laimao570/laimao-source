import SwiftUI

@main
struct LaimaoSourceApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var downloads = DownloadManager.shared
    @State private var showSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                // 第一帧就深蓝：系统启动图被缓存成旧白图时，
                // 首帧也不闪白（1.0.9 真机依旧闪白的兜底）
                Color.brand.ignoresSafeArea()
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
                try? await Task.sleep(nanoseconds: 500_000_000)
                store.checkAnnouncementIfNeeded()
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
            // 1.1.1 无缝不跳：图标固定屏幕正中 112，与系统启动图
            // 同图同尺寸同位置；标题用 offset 挂在下方，不参与居中计算，
            // 否则图标被标题顶偏，启动图→开屏跳一下（洋洋哥哥录屏）
            Image("LaunchIcon")
                .resizable()
                .scaledToFit()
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
            .offset(y: 96)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL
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
            // 去下载：直达源条目里的 IPA 直链；查看详情走应用内下载+一键转签
            Button("去下载") {
                if let link = store.availableUpdate?.downloadUrl,
                   let url = URL(string: link) {
                    openURL(url)
                } else {
                    showUpdateDetail = true
                }
            }
            Button("查看详情") { showUpdateDetail = true }
            Button("忽略此版") { store.ignoreAvailableUpdate() }
            Button("稍后", role: .cancel) { store.dismissUpdateForThisLaunch() }
        } message: {
            Text(updateAlertMessage)
        }
        .sheet(isPresented: $store.showAnnouncement) {
            UpdateAnnouncementView()
                .environmentObject(store)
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
                        colors: [Color.brand.opacity(0.58), Color.brand.opacity(0.46)],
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


/// 更新公告：新版弹窗更新内容，可关闭不再提醒，设置里可看（1.1.4）
struct UpdateAnnouncementView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("赖猫软件源 \(AppConfig.currentVersion)")
                        .font(.title2).fontWeight(.bold)
                    Text(AppConfig.slogan)
                        .font(.subheadline).foregroundColor(.secondary)
                    Text(AppConfig.releaseNotes)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .glassSurface(cornerRadius: 16)
                    Button("知道了") { store.dismissAnnouncement(mute: false); dismiss() }
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .glassSurface(cornerRadius: 16, tint: .brand, interactive: true)
                    Button("关闭，不再提醒") { store.dismissAnnouncement(mute: true); dismiss() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .padding(16)
            }
            .ambientPageBackground()
            .navigationTitle("更新公告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { store.dismissAnnouncement(mute: false); dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
