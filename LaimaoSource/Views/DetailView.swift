import SwiftUI

/// 应用详情 + 一键转签分裂按钮（左点默认签名器，右点 ▾ 展开全部）
struct DetailView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var downloads: DownloadManager
    var app: CatalogApp

    @State private var resolved: CatalogApp?
    @State private var selectedDownloadUrl: String?
    @State private var selectedVersionLabel: String?
    @State private var toast: String?
    @State private var isLoadingRelease = false

    /// 优先用本地最新条目，避免快照过期
    private var current: CatalogApp {
        resolved ?? store.latestEntry(for: app) ?? app
    }

    private var downloadUrl: String? {
        selectedDownloadUrl ?? current.downloadUrl
    }

    private var defaultSigner: SignerOption {
        Signer.option(
            id: store.defaultSignerId,
            customName: store.customSignerName,
            customTemplate: store.customSignerTemplate
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                metaStrip
                tagsRow
                downloadSection
                if let text = current.detailText ?? current.summary, !text.isEmpty {
                    infoCard(title: "说明", text: text)
                }
                if let notes = current.versionNotes, !notes.isEmpty {
                    infoCard(title: "更新说明", text: notes)
                }
                if !current.versions.isEmpty {
                    versionsCard
                }
                if current.repo != nil {
                    repoCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color.pageBackground)
        .dynamicTypeSize(.xSmall ... .xLarge)
        .navigationTitle(current.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    store.toggleFavorite(current)
                    showToast(store.isFavorite(current) ? "已收藏，有新版会提醒你" : "已取消收藏")
                } label: {
                    Image(systemName: store.isFavorite(current) ? "star.fill" : "star")
                        .foregroundColor(.brand)
                }
                .accessibilityLabel(store.isFavorite(current) ? "取消收藏" : "收藏")
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let toast {
                    Text(toast)
                        .font(.caption)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                }
                splitButton
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .task { await loadReleaseIfNeeded() }
    }

    private var header: some View {
        VStack(spacing: 10) {
            AppIconView(urlString: current.iconUrl, name: current.name, size: 84)
            Text(current.name)
                .font(.title2)
                .fontWeight(.bold)
            if let summary = current.summary, !summary.isEmpty {
                Text(summary)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.top, 12)
    }

    private var metaStrip: some View {
        HStack(spacing: 0) {
            metaItem(value: current.version ?? "—", label: "版本")
            Divider().frame(height: 36)
            metaItem(value: Format.size(current.sizeBytes) ?? "—", label: "大小")
            Divider().frame(height: 36)
            metaItem(value: current.minOS.map { "iOS \($0)+" } ?? "—", label: "最低系统")
            Divider().frame(height: 36)
            metaItem(value: Format.date(current.updatedAt) ?? "—", label: "更新")
        }
        .padding(.vertical, 14)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func metaItem(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var tagsRow: some View {
        HStack(spacing: 8) {
            OriginTag(text: current.originLabel)
            OriginTag(text: current.appCategory.rawValue)
            if let stars = Format.stars(current.stars) {
                OriginTag(text: stars)
            }
            if let bundleId = current.bundleId {
                Text(bundleId)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    /// 应用内下载：点下载在本 App 里下，进度/暂停/继续都在这里；下完可转签或分享
    @ViewBuilder
    private var downloadSection: some View {
        if let url = downloadUrl {
            if let record = downloads.record(forUrl: url) {
                DownloadRow(record: record) { perform(signer: defaultSigner) }
            } else {
                Button {
                    downloads.start(app: current, urlString: url, version: selectedVersionLabel)
                    showToast("开始下载，进度在收藏页「已下载」也能看")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.to.line")
                        Text("下载到本机" + (Format.size(current.sizeBytes).map { "（\($0)）" } ?? ""))
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.brand)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.brand.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func infoCard(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
            Text(Self.normalized(text))
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.leading)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var versionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("历史版本")
                .font(.headline)
            ForEach(current.versions) { entry in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.version)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text([Format.fullDate(entry.date), Format.size(entry.sizeBytes), entry.minOS.map { "iOS \($0)+" }]
                            .compactMap { $0 }
                            .joined(separator: " · "))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if let url = entry.downloadUrl {
                        Button(selectedDownloadUrl == url ? "已选" : "选此版") {
                            selectedDownloadUrl = url
                            selectedVersionLabel = entry.version
                            showToast("转签将使用 \(entry.version) 版直链")
                        }
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.brand)
                        Button("复制") {
                            Signer.copy(url)
                            showToast("直链已复制")
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }
                if entry.id != current.versions.last?.id {
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var repoCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .foregroundColor(.brand)
            VStack(alignment: .leading, spacing: 2) {
                Text(current.repo ?? "")
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text("GitHub 仓库")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if let repo = current.repo, let url = URL(string: "https://github.com/\(repo)") {
                Link("打开", destination: url)
                    .font(.subheadline)
                    .foregroundColor(.brand)
            }
        }
        .padding(16)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// 分裂按钮：左点默认签名器，右点 ▾ 展开 LCSign/Feather/SideStore/AltStore/
    /// TrollStore/LiveContainer/自定义 + 复制直链。未核实/唤起失败自动回退复制直链。
    private var splitButton: some View {
        HStack(spacing: 2) {
            Button {
                perform(signer: defaultSigner)
            } label: {
                HStack(spacing: 8) {
                    if isLoadingRelease {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(mainButtonTitle)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                .background(Color.brand)
            }
            Menu {
                Section("换个签名器安装") {
                    ForEach(Signer.allOptions(
                        customName: store.customSignerName,
                        customTemplate: store.customSignerTemplate
                    )) { option in
                        Button {
                            if option.id != "copy" {
                                store.defaultSignerId = option.id
                            }
                            perform(signer: option)
                        } label: {
                            if option.id == store.defaultSignerId {
                                Label(option.name + "（默认）", systemImage: "checkmark")
                            } else if let note = option.note {
                                Label(option.name, systemImage: "info.circle")
                                Text(note)
                            } else {
                                Text(option.name)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                    .frame(width: 54, height: 54)
                    .background(Color.brand.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
    }

    /// 源文案里常带多余空格，显示前收拢，避免正文拉出大空隙。
    static func normalized(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: "[ \t]+", with: " ", options: .regularExpression)
        for mark in ["。", "，", "、", "：", "；", "）", "！", "？"] {
            result = result.replacingOccurrences(of: mark + " ", with: mark)
        }
        result = result.replacingOccurrences(of: " （", with: "（")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var mainButtonTitle: String {
        if downloadUrl == nil {
            return isLoadingRelease ? "正在查最新 Release…" : "暂无 IPA 直链，复制仓库链接"
        }
        let versionSuffix = selectedVersionLabel.map { "（\($0)）" } ?? ""
        if defaultSigner.isCopyOnly {
            return "复制直链去 \(defaultSigner.name) 安装\(versionSuffix)"
        }
        return "用 \(defaultSigner.name) 安装\(versionSuffix)"
    }

    private func perform(signer: SignerOption) {
        guard let url = downloadUrl else {
            if let repo = current.repo {
                Signer.copy("https://github.com/\(repo)")
                showToast("这个条目暂无 IPA 直链，仓库链接已复制")
            } else {
                showToast("这个条目暂无下载直链")
            }
            return
        }
        Signer.perform(option: signer, ipaUrl: url) { message in
            showToast(message)
        }
    }

    private func showToast(_ message: String) {
        withAnimation { toast = message }
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            withAnimation { if toast == message { toast = nil } }
        }
    }

    /// GitHub 搜索/目录条目可能没有直链：打开详情时查最新 Release 补全。
    private func loadReleaseIfNeeded() async {
        guard current.downloadUrl == nil, let repo = current.repo, !repo.isEmpty else { return }
        isLoadingRelease = true
        defer { isLoadingRelease = false }
        do {
            let release = try await Network.fetchLatestRelease(
                repo: repo,
                etag: nil,
                token: store.githubToken.isEmpty ? nil : store.githubToken
            )
            var updated = current
            if updated.version == nil { updated.version = release.version }
            if updated.sizeBytes == nil { updated.sizeBytes = release.sizeBytes }
            updated.downloadUrl = release.downloadUrl
            if updated.updatedAt == nil { updated.updatedAt = release.publishedAt }
            if updated.versionNotes == nil { updated.versionNotes = release.notes }
            resolved = updated
        } catch {
            // 查不到就保持原样，按钮会提示复制仓库链接
        }
    }
}
