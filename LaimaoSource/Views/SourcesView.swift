import SwiftUI
import UIKit

/// 软件源：订阅列表、粘贴添加、启停/删除、健康点+耗时、点源看应用
struct SourcesView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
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
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.brand)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    SectionHeader(title: "已订阅")
                    ForEach(store.sources) { source in
                        sourceCard(source)
                    }

                    formatCard
                    Text("健康状态点：绿正常 / 黄缓慢 / 红拉取失败。第三方源内容由源站负责，界面如实标注来源。")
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
            .navigationDestination(for: SourceSubscription.self) { source in
                SourceDetailView(sourceId: source.id)
            }
            .refreshable { await store.refreshAll() }
            .sheet(isPresented: $showAdd) {
                AddSourceView()
                    .environmentObject(store)
            }
        }
    }

    private func sourceCard(_ source: SourceSubscription) -> some View {
        VStack(alignment: .leading, spacing: 12) {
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
                Text(error + (source.apps.isEmpty ? "" : "，已显示上次缓存"))
                    .font(.caption)
                    .foregroundColor(.red)
            }
            HStack(spacing: 10) {
                NavigationLink(value: source) {
                    Text("查看 \(source.apps.count) 个应用")
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundColor(.brand)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.brand.opacity(0.12))
                        .clipShape(Capsule())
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
                .tint(.brand)
                if !source.isPreset {
                    Button(role: .destructive) {
                        store.removeSource(id: source.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("删除源")
                }
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .opacity(source.enabled ? 1 : 0.55)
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
            .background(Color.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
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

/// 某个源的应用列表
struct SourceDetailView: View {
    @EnvironmentObject private var store: AppStore
    var sourceId: String

    private var source: SourceSubscription? {
        store.sources.first(where: { $0.id == sourceId })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let source {
                    if source.apps.isEmpty {
                        EmptyHint(
                            icon: "tray",
                            title: "这个源还没有应用",
                            message: source.lastError ?? "下拉刷新拉取一次。"
                        )
                    } else {
                        ForEach(source.apps) { app in
                            NavigationLink(value: app) {
                                AppRow(app: app, trailingText: "获取")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    EmptyHint(icon: "questionmark.circle", title: "源不存在", message: "可能已被删除。")
                }
            }
            .padding(16)
        }
        .background(Color.pageBackground)
        .navigationTitle(source?.name ?? "软件源")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refreshSource(id: sourceId) }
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
