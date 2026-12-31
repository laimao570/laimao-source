import SwiftUI
import UIKit

/// 软件源：订阅列表、粘贴添加、启停/删除、健康点+耗时、点源看应用
struct SourcesView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showAdd = false
    @State private var showManual = false
    @State private var draggingId: String? = nil
    @State private var dragOffsetY: CGFloat = 0
    /// 1.1.4：堆叠展开看全局——下滑自动展开全部卡片，回顶部收起堆叠
    @State private var stackExpanded = false
    @State private var pressedId: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var stackAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.82)
    }
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    GeometryReader { geo in
                        Color.clear.preference(key: ScrollOffsetKey.self,
                                               value: geo.frame(in: .named("sourcesScroll")).minY)
                    }
                    .frame(height: 0)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("软件源")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                        Text("已订阅 \(store.sources.count) 个 · 拉取失败时保留上次缓存")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 8)

                    Button {
                        showAdd = true
                    } label: {
                        HStack {
                            Image(systemName: "plus")
                            Text("粘贴链接添加软件源")
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .glassSurface(cornerRadius: 16, tint: .brand, interactive: true)
                    }

                    Button { showManual = true } label: {
                        HStack {
                            Image(systemName: "square.and.pencil")
                            Text("手动录入单个软件").fontWeight(.semibold)
                            Spacer()
                            Text("\(store.manualApps.count) 个").foregroundColor(.secondary)
                        }
                        .foregroundColor(.brand)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .padding(.horizontal, 14)
                        .glassSurface(cornerRadius: 16, interactive: true)
                    }
                    if !store.manualApps.isEmpty {
                        ForEach(store.manualApps) { app in
                            HStack(spacing: 12) {
                                AppIconView(urlString: app.iconUrl, name: app.name, size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.headline).lineLimit(1)
                                    Text(app.summary ?? app.bundleId ?? "").font(.caption)
                                        .foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                ShareLink(item: store.exportManualAppsJSON()) {
                                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                                }.accessibilityLabel("导出源条目")
                                Button(role: .destructive) { store.removeManualApp(id: app.id) } label: {
                                    Image(systemName: "trash").frame(width: 34, height: 44)
                                }.accessibilityLabel("删除录入")
                            }
                            .padding(12).glassSurface(cornerRadius: 16)
                        }
                    }

                    HStack {
                        SectionHeader(title: "已订阅")
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(stackAnimation) { stackExpanded.toggle() }
                        } label: {
                            Label(stackExpanded ? "收起堆叠" : "展开全部",
                                  systemImage: stackExpanded ? "rectangle.stack.fill" : "rectangle.stack")
                                .font(.subheadline)
                                .frame(minHeight: 44)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        Menu {
                            Button("手动顺序") { store.sortSources(mode: "manual") }
                            Button("按名称") { store.sortSources(mode: "name") }
                            Button("按应用条数") { store.sortSources(mode: "count") }
                            Button("按最近更新") { store.sortSources(mode: "recent") }
                        } label: {
                            Label("排序", systemImage: "arrow.up.arrow.down")
                                .frame(minHeight: 44)
                        }
                    }
                    // 错位堆叠：等高卡片往上收紧重叠，被压住的只露名称行，
                    // 点名称进源；长按拖动调顺序（去掉上下箭头），顺序持久化
                    VStack(spacing: stackExpanded ? 14 : -92) {
                        ForEach(Array(store.sources.enumerated()), id: \.element.id) { index, source in
                            sourceCard(source)
                                .contentShape(Rectangle())
                                .onTapGesture { path.append(source) }
                                .offset(y: draggingId == source.id ? dragOffsetY : 0)
                                .scaleEffect(draggingId == source.id ? 1.03
                                             : (pressedId == source.id ? 0.985 : 1))
                                .shadow(color: .black.opacity(draggingId == source.id ? 0.18 : 0),
                                        radius: 16, y: 8)
                                .animation(stackAnimation, value: pressedId)
                                .animation(stackAnimation, value: draggingId)
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { _ in pressedId = source.id }
                                        .onEnded { _ in pressedId = nil }
                                )
                                .zIndex(draggingId == source.id ? 99 : Double(index))
                                .gesture(
                                    LongPressGesture(minimumDuration: 0.35)
                                        .sequenced(before: DragGesture())
                                        .onChanged { value in
                                            if case .second(true, let drag?) = value {
                                                if draggingId != source.id {
                                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                                }
                                                draggingId = source.id
                                                dragOffsetY = drag.translation.height
                                            }
                                        }
                                        .onEnded { value in
                                            defer { draggingId = nil; dragOffsetY = 0 }
                                            guard case .second(true, let drag?) = value else { return }
                                            let step: CGFloat = stackExpanded ? 162 : 56 // 展开卡高148+间距14；堆叠只露名称行
                                            let delta = Int((drag.translation.height / step).rounded())
                                            let target = min(max(index + delta, 0), store.sources.count - 1)
                                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                                store.moveSource(from: index, to: target)
                                            }
                                        }
                                )
                        }
                    }
                    .animation(stackAnimation, value: stackExpanded)
                    .padding(.bottom, 22)

                    formatCard
                    Text("健康状态点：绿正常 / 黄缓慢 / 红拉取失败。第三方源内容由源站负责，界面如实标注来源。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 112)  // 悬浮玻璃栏留白
            }
            .coordinateSpace(name: "sourcesScroll")
            .onPreferenceChange(ScrollOffsetKey.self) { offset in
                // 下滑展开看全局，回到顶部收起堆叠（滞回防抖）
                if offset < -140, !stackExpanded {
                    withAnimation(stackAnimation) { stackExpanded = true }
                } else if offset > -30, stackExpanded {
                    withAnimation(stackAnimation) { stackExpanded = false }
                }
            }
            .ambientPageBackground()
            .navigationBarHidden(true)
            .navigationDestination(for: CatalogApp.self) { app in
                DetailView(app: app)
            }
            .navigationDestination(for: SourceSubscription.self) { source in
                SourceDetailView(sourceId: source.id)
            }
            .refreshable { store.startBackgroundRefresh() } // 缓存先显示，后台刷新不转圈等
            .sheet(isPresented: $showAdd) {
                AddSourceView()
                    .environmentObject(store)
            }
            .sheet(isPresented: $showManual) {
                ManualAppFormView()
                    .environmentObject(store)
            }
        }
    }

    private func sourceCard(_ source: SourceSubscription) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AppIconView(urlString: source.iconUrl, name: source.name, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(source.name)
                            .font(.headline)
                            .lineLimit(1)
                        if source.isPreset { OriginTag(text: "预置") }
                    }
                    Text(source.url)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(healthColor(source.health))
                            .frame(width: 8, height: 8)
                        Text(source.health.label)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let ms = source.latencyMs {
                        Text("\(ms) ms")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            if let error = source.lastError, source.health == .failed {
                // 1.1.3：报错收进卡内单行截断，不撑高卡片
                Text(error + (source.apps.isEmpty ? "" : "，已显示上次缓存"))
                    .font(.caption)
                    .foregroundColor(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 6) {
                NavigationLink(value: source) {
                    // 1.1.1：字改白色（深蓝字压深蓝玻璃看不见）；定宽136+箭头34，
                    // 一行总宽收进卡片，开关不再被裁出屏幕
                    Text("查看 \(source.apps.count.formatted()) 个应用")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 136, height: 40)
                        .glassCapsule(tint: .brand)
                }
                .buttonStyle(.plain)
                Button("刷新") {
                    Task { await store.refreshSource(id: source.id) }
                }
                .font(.subheadline)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { source.enabled },
                    set: { store.setSourceEnabled(id: source.id, enabled: $0) }
                ))
                .labelsHidden()
                .fixedSize()
                .tint(.brand)
                if true { // 1.1.3：预置源也可删
                    Button(role: .destructive) {
                        store.removeSource(id: source.id)
                    } label: {
                        Image(systemName: "trash").frame(width: 34, height: 44)
                    }
                    .accessibilityLabel("删除源")
                }
            }
        }
        .padding(14)
        .frame(height: 148, alignment: .top) // 卡片等高对齐
        // 1.1.3：堆叠卡加实底遮挡下层——清澈玻璃太透，下层按钮文字透出重叠；
        // 实底在玻璃下、内容上，只露名称干净；停用改去色不用透明（透明又透下层）
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.systemBackground).opacity(0.92))
        )
        .glassSurface(cornerRadius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .saturation(source.enabled ? 1 : 0.35)
    }

    private func healthColor(_ health: SourceHealth) -> Color {
        switch health {
        case .ok: return .green
        case .slow: return .yellow
        case .failed: return .red
        case .unknown: return .gray
        }
    }

    private var formatCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "可添加的源格式")
            VStack(alignment: .leading, spacing: 10) {
                formatRow("AltSource 源", "AltStore / SideStore 通用")
                Divider()
                formatRow("TeleStore 源", "频道类源")
                Divider()
                formatRow("Polaris JSON", "开源雷达目录")
            }
            .padding(14)
            .glassSurface(cornerRadius: 18)
        }
    }

    private func formatRow(_ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline)
            Text("·").foregroundColor(.secondary)
            Text(subtitle)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
        }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// 某个源的应用列表
struct SourceDetailView: View {
    @EnvironmentObject private var store: AppStore
    var sourceId: String
    /// 分页渲染：大源两万条也只先画 100 行，滑到底再加一批，绝不全量渲染
    @State private var visibleCount = 60
    @State private var category: CategoryFilter = .all
    /// 分类过滤结果（后台算好缓存，滑动时不重复过滤两万条）
    @State private var filteredApps: [CatalogApp] = []
    @State private var categoryCounts: [CategoryFilter: Int] = [:]

    private var source: SourceSubscription? {
        store.sources.first(where: { $0.id == sourceId })
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let source {
                    if source.apps.isEmpty {
                        EmptyHint(
                            icon: "tray",
                            title: "这个源还没有应用",
                            message: source.lastError ?? "下拉刷新拉取一次。"
                        )
                    } else {
                        CategoryFilterBar(selection: $category, counts: categoryCounts)
                        Text(category == .all ? "共 \(source.apps.count) 个应用" : "「\(category.rawValue)」共 \(filteredApps.count) 个应用")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if filteredApps.isEmpty && category != .all {
                            EmptyHint(icon: "tray", title: "这一类没有应用", message: "源内按名称和简介粗分，换个分类或切「全部」看看。")
                        }
                        ForEach(Array((filteredApps.isEmpty && category == .all ? source.apps : filteredApps).prefix(visibleCount))) { app in
                            NavigationLink(value: app) {
                                AppRow(app: app, trailingText: "获取").equatable()
                            }
                            .buttonStyle(.plain)
                        }
                        if visibleCount < filteredApps.count {
                            Button("加载更多（已显示 \(visibleCount) / \(filteredApps.count)）") {
                                visibleCount += 60
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .onAppear { visibleCount += 60 }
                        }
                    }
                } else {
                    EmptyHint(icon: "questionmark.circle", title: "源不存在", message: "可能已被删除。")
                }
            }
            .padding(16)
        }
        .ambientPageBackground()
        .navigationTitle(source?.name ?? "软件源")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refreshSource(id: sourceId) }
        .onAppear { store.floatingBarHiddenCount += 1 }
        .onDisappear { store.floatingBarHiddenCount = max(0, store.floatingBarHiddenCount - 1) }
        .task(id: category.rawValue + "|" + String(source?.apps.count ?? 0)) {
            await refilter()
        }
    }

    /// 分类过滤放后台：大源两万条也只在切分类/数据变化时算一次，分页逻辑不变
    private func refilter() async {
        guard let apps = source?.apps else { filteredApps = []; return }
        let filter = category
        let result = await Task.detached(priority: .userInitiated) {
            var counts: [CategoryFilter: Int] = [.all: apps.count]
            for app in apps {
                if let f = CategoryFilter(rawValue: app.appCategory.rawValue) {
                    counts[f, default: 0] += 1
                }
            }
            let filtered = filter == .all ? apps : apps.filter { $0.matchesCategory(filter) }
            return (filtered, counts)
        }.value
        guard filter == category else { return }
        filteredApps = result.0
        categoryCounts = result.1
        visibleCount = 60
    }
}

/// 粘贴链接添加源
struct AddSourceView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var errorText: String?
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://…/source.json", text: $urlText)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("粘贴剪贴板链接") {
                        if let text = UIPasteboard.general.string {
                            urlText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                } footer: {
                    Text("支持 AltSource / TeleStore / Polaris JSON 三种格式。添加时会先拉取解析，成功才订阅；填错链接会明确报错，不影响已有源。")
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .foregroundColor(.red)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("添加软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding {
                        ProgressView()
                    } else {
                        Button("添加") { add() }
                            .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
    }

    private func add() {
        isAdding = true
        errorText = nil
        Task {
            let error = await store.addSource(urlString: urlText)
            isAdding = false
            if let error {
                errorText = error
            } else {
                dismiss()
            }
        }
    }
}


/// 手动录入单个软件：名称/图标/版本/BundleID/IPA链接/简介
struct ManualAppFormView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var iconUrl = ""
    @State private var version = ""
    @State private var bundleId = ""
    @State private var downloadUrl = ""
    @State private var summary = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("软件信息") {
                    TextField("名称（必填）", text: $name)
                    TextField("图标链接", text: $iconUrl).keyboardType(.URL).autocorrectionDisabled()
                    TextField("版本，如 1.0.0", text: $version)
                    TextField("Bundle ID", text: $bundleId).autocorrectionDisabled()
                    TextField("IPA 下载链接（必填）", text: $downloadUrl).keyboardType(.URL).autocorrectionDisabled()
                    TextField("简介", text: $summary, axis: .vertical).lineLimit(2...5)
                }
                Section {
                    Text("录入后在发现和搜索里可见，标「手动录入」；软件源页可导出 JSON 条目同步到自己的源。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("手动录入")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.addManualApp(name: name, iconUrl: iconUrl, version: version,
                                           bundleId: bundleId, downloadUrl: downloadUrl, summary: summary)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                              || downloadUrl.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
