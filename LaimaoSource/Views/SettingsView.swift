import SwiftUI
import UniformTypeIdentifiers

/// 设置：默认签名器、自定义安装器模板、外观、开屏、GitHub Token、导入导出、致谢
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument = BackupDocument(data: Data())
    @State private var message: String?
    @State private var showUpdateDetail = false

    var body: some View {
        NavigationStack {
            Form {
                presetSourcesSection
                signerSection
                appearanceSection
                tokenSection
                dataSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .ambientPageBackground()
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: "laimao-source-backup"
            ) { result in
                switch result {
                case .success:
                    message = "备份已导出（不含 GitHub Token 和解锁码）"
                case .failure(let error):
                    message = "导出失败，检查存储空间后重试"
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.json]
            ) { result in
                switch result {
                case .success(let url):
                    importBackup(from: url)
                case .failure(let error):
                    message = "导入失败，确认文件是赖猫软件源备份"
                }
            }
            .sheet(isPresented: $showUpdateDetail, onDismiss: {
                store.updatePresentedInSettings = false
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
            .alert("提示", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("好", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private var presetSourcesSection: some View {
        Section {
            ForEach(AppStore.presetSources(), id: \.url) { preset in
                Toggle(preset.name, isOn: Binding(
                    get: { store.isPresetSourceOn(url: preset.url) },
                    set: { store.setPresetSource(url: preset.url, on: $0) }
                ))
            }
        } header: {
            Text("内置软件源")
        } footer: {
            Text("默认全关。打开才订阅并显示在软件源页，关掉即移除订阅。")
        }
    }

    private var signerSection: some View {
        Section {
            Picker("默认签名器", selection: $store.defaultSignerId) {
                ForEach(Signer.allOptions(
                    customName: store.customSignerName,
                    customTemplate: store.customSignerTemplate
                )) { option in
                    Text(option.name).tag(option.id)
                }
            }
            Toggle("转签后自动删除本地包", isOn: $store.deleteAfterTransfer)
                .tint(.brand)
            Picker("直链转签线路", selection: $store.directLinkRoute) {
                Text("加速镜像（失效自动回退原链）").tag("mirror")
                Text("GitHub 原链").tag("original")
            }
            TextField("自定义安装器名称", text: $store.customSignerName)
            TextField("自定义模板，如 myapp://install?url={url}", text: $store.customSignerTemplate)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .font(.callout)
        } header: {
            Text("一键转签")
        } footer: {
            Text("默认本机下载后分享 IPA 文件给签名器本地导入，转完按开关自动删本地包不占空间；直链转签不落本地，GitHub 直链可走加速镜像、探活不通自动回退原链，但签名器自行下载仍可能中断。自定义模板占位符：{url} 直链原样、{url_encoded} 直链编码。")
        }
    }

    private var appearanceSection: some View {
        Section("外观") {
            Picker("深浅色", selection: $store.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            Toggle("开屏动画", isOn: $store.splashEnabled)
                .tint(.brand)
        }
    }

    private var tokenSection: some View {
        Section {
            SecureField("GitHub Token（可选）", text: $store.githubToken)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .frame(minHeight: 44)
            Button {
                Task { await store.checkTokenQuota() }
            } label: {
                HStack {
                    Text(store.githubToken.isEmpty ? "查看当前配额" : "校验 Token 并查看配额")
                    Spacer()
                    if store.tokenChecking { ProgressView() }
                }.frame(minHeight: 44)
            }
            .disabled(store.tokenChecking)
            if let quota = store.tokenQuota {
                Text(quota).font(.subheadline)
                    .foregroundColor(quota.hasPrefix("校验失败") ? .red : .green)
            }
        } header: {
            Text("GitHub")
        } footer: {
            Text("填了可把 GitHub 接口限额从 60 次/小时提到 5000 次/小时。Token 只存本机，不进导出备份，也不会上传到任何服务器。")
        }
    }

    private var dataSection: some View {
        Section {
            Button("导出备份 JSON") {
                do {
                    exportDocument = BackupDocument(data: try store.exportData())
                    showExporter = true
                } catch {
                    message = "导出失败，检查存储空间后重试"
                }
            }
            Button("导入备份 JSON") {
                showImporter = true
            }
            Button("立即刷新赖猫收录与软件源") {
                Task { await store.refreshAll() }
            }
        } header: {
            Text("数据")
        } footer: {
            Text("备份含订阅源、收藏与设置，不含 GitHub Token 和软件源解锁码（解锁码只存本机钥匙串，换机需重新填）。导入会覆盖当前订阅与收藏。")
        }
    }

    private var aboutSection: some View {
        Section {
            NavigationLink("致谢与开源说明") {
                AboutView()
            }
            HStack {
                Text("当前版本")
                Spacer()
                Text("\(AppConfig.currentVersion) (\(AppConfig.currentBuild))")
                    .foregroundColor(.secondary)
            }
            NavigationLink("更新公告") {
                UpdateAnnouncementView()
            }
            Toggle("新版公告提醒", isOn: Binding(
                get: { !store.announcementMuted },
                set: { store.announcementMuted = !$0 }
            ))
            Button {
                Task {
                    let result = await store.checkForUpdate(manual: true)
                    if store.availableUpdate != nil {
                        store.updatePresentedInSettings = true
                        showUpdateDetail = true
                    } else if let result {
                        message = result
                    }
                }
            } label: {
                HStack {
                    Text("检查更新")
                    Spacer()
                    if store.isCheckingUpdate {
                        ProgressView()
                    }
                }
            }
            .disabled(store.isCheckingUpdate)
        } header: {
            Text("关于")
        } footer: {
            Text("\(AppConfig.appName) · \(AppConfig.slogan)。未签名 IPA 需自备证书签名安装；本 App 不托管 IPA、不提供签名服务。")
        }
    }

    private func importBackup(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try store.importData(data)
            message = "备份已导入"
            Task { await store.refreshAll() }
        } catch {
            message = "导入失败，确认文件是赖猫软件源备份"
        }
    }
}

/// 致谢页：借鉴 capbeard/polaris + AGPL 说明 + 签名器模板出处
struct AboutView: View {
    var body: some View {
        List {
            Section("致谢") {
                Text("本 App 借鉴了开源项目 capbeard/polaris（AGPL-3.0）的玩法与信息结构：开源应用与侧载雷达、双目录聚合、收藏追更、一键转签。界面与代码为原生 SwiftUI 自行重写，未复制其代码、素材与文案。")
                    .font(.subheadline)
                Link("capbeard/polaris（GitHub）", destination: URL(string: "https://github.com/capbeard/polaris")!)
                Text("发现页「赖猫收录」部分条目数据借鉴 capbeard/polaris 的公开目录文件。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("大源导入与 LCSign 一键转入机制借鉴开源项目 sngxpro3/Getipa（Apache-2.0）：列表虚拟化渲染、后台解析、loadcontroller://import 联动。代码为自行重写，未复制其源码；Apache-2.0 说明保留。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section("开源协议") {
                Text("本项目按 AGPL-3.0 发布：可自由使用、修改与分发；分发修改版（包括通过网络提供服务）时须以 AGPL-3.0 公开对应源码并保留本说明。协议全文见 gnu.org/licenses/agpl-3.0。")
                    .font(.subheadline)
                Link("AGPL-3.0 全文", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
            }
            Section("签名器唤起模板出处") {
                ForEach(Signer.builtIn) { option in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(option.name)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        if let template = option.template {
                            Text(template)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text("只复制直链")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if let source = option.sourceNote {
                            Text("出处：\(source)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if let note = option.note {
                            Text(note)
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            Section("数据说明") {
                Text("赖猫收录与赖猫软件源为自有数据；第三方软件源内容由源站负责，界面如实标注来源。所有收藏、订阅与设置只存本机。")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("致谢与开源说明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 导出用 JSON 文档
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
