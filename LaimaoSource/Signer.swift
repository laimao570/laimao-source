import Foundation
import SwiftUI
import UIKit

/// 一键转签配置表：模板均来自各签名器官方文档/源码核实（2026-12-30），
/// 未核实的一律 copyOnly（只复制直链），不编造 scheme。
/// 占位符：{IPA} = 直链原样；{IPA_ENCODED} = 直链百分号编码。
struct SignerOption: Identifiable, Hashable {
    var id: String
    var name: String
    /// nil = 只复制直链
    var template: String?
    var note: String?
    /// 出处说明（设置/致谢里展示）
    var sourceNote: String?

    var isCopyOnly: Bool { template == nil }
}

enum Signer {
    static let builtIn: [SignerOption] = [
        SignerOption(
            id: "lcsign",
            name: "LCSign",
            template: "loadcontroller://import?url={IPA_ENCODED}&name={NAME_ENCODED}",
            note: "URL 转入：LCSign 自行下载直链，GitHub 直连可能中断；推荐本机下载后分享文件",
            sourceNote: "借鉴开源项目 sngxpro3/Getipa（Apache-2.0）LCSign 联动实现核实：loadcontroller://import?url=&name=&sha256="
        ),
        SignerOption(
            id: "feather",
            name: "Feather",
            template: "feather://install/{IPA}",
            note: "直链必须 https 且不能编码",
            sourceNote: "claration/feather issue #193 及提交 e4b0dac"
        ),
        SignerOption(
            id: "sidestore",
            name: "SideStore",
            template: "sidestore://install?url={IPA_ENCODED}",
            note: nil,
            sourceNote: "SideStore 官方文档 URL Schema 页（docs.sidestore.io）"
        ),
        SignerOption(
            id: "altstore",
            name: "AltStore",
            template: "altstore://install?url={IPA_ENCODED}",
            note: nil,
            sourceNote: "AltStore 官方源码 SceneDelegate"
        ),
        SignerOption(
            id: "trollstore",
            name: "TrollStore",
            template: "apple-magnifier://install?url={IPA}",
            note: "需已装 TrollStore，仅 iOS 14–16.6.1 / 17.0；系统无法探测是否已装",
            sourceNote: "TrollStore 官方 README"
        ),
        SignerOption(
            id: "livecontainer",
            name: "LiveContainer",
            template: "livecontainer://install?url={IPA}",
            note: nil,
            sourceNote: "LiveContainer 官方 3.3.0 Release 说明"
        ),
    ]

    static let copyOption = SignerOption(id: "copy", name: "复制直链", template: nil, note: nil, sourceNote: nil)

    static func option(id: String, customName: String, customTemplate: String) -> SignerOption {
        if id == "custom" {
            return SignerOption(
                id: "custom",
                name: customName.isEmpty ? "自定义安装器" : customName,
                template: customTemplate.isEmpty ? nil : customTemplate,
                note: customTemplate.isEmpty ? "还没在设置里填自定义模板，先复制直链" : nil,
                sourceNote: "用户自填模板"
            )
        }
        if id == "copy" { return copyOption }
        return builtIn.first(where: { $0.id == id }) ?? builtIn[0]
    }

    static func allOptions(customName: String, customTemplate: String) -> [SignerOption] {
        builtIn + [option(id: "custom", customName: customName, customTemplate: customTemplate), copyOption]
    }

    /// GitHub 直链加速镜像前缀（2026-12-30 实测 gh-proxy.com 对 Release 直链返回 206）。
    /// 只对 github.com / raw.githubusercontent.com 生效，其他直链原样。
    static func mirrored(_ ipaUrl: String) -> String? {
        guard let host = URL(string: ipaUrl)?.host?.lowercased(),
              host == "github.com" || host.hasSuffix(".githubusercontent.com") else { return nil }
        return "https://gh-proxy.com/" + ipaUrl
    }

    /// 直链转签（不落本地）：route=mirror 时先探活镜像（Range 请求 1 字节，6 秒超时），
    /// 通了用镜像交给签名器，不通自动回退 GitHub 原链；route=original 直接用原链。
    static func performDirect(
        option: SignerOption, ipaUrl: String, route: String,
        completion: @escaping (String) -> Void
    ) {
        guard route == "mirror", option.template != nil, let mirror = mirrored(ipaUrl),
              let probeUrl = URL(string: mirror) else {
            perform(option: option, ipaUrl: ipaUrl, completion: completion)
            return
        }
        completion("正在探活加速镜像…")
        var request = URLRequest(url: probeUrl)
        request.timeoutInterval = 6
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        URLSession.shared.dataTask(with: request) { _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                if status == 200 || status == 206 {
                    perform(option: option, ipaUrl: mirror) { message in
                        completion(message + "（加速镜像，不占本地）")
                    }
                } else {
                    perform(option: option, ipaUrl: ipaUrl) { message in
                        completion("镜像不通，已回退原链。" + message)
                    }
                }
            }
        }.resume()
    }

    /// 执行转签：能唤起就唤起，失败/未核实回退复制直链。completion 回一句给用户看的话。
    static func perform(option: SignerOption, ipaUrl: String, completion: @escaping (String) -> Void) {
        guard let template = option.template else {
            copy(ipaUrl)
            if let note = option.note {
                completion("直链已复制。\(note)")
            } else {
                completion("直链已复制")
            }
            return
        }
        // Feather 要求 https 直链且禁止编码
        if option.id == "feather", !ipaUrl.lowercased().hasPrefix("https://") {
            copy(ipaUrl)
            completion("Feather 只接受 https 直链，已复制直链")
            return
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = ipaUrl.addingPercentEncoding(withAllowedCharacters: allowed) ?? ipaUrl
        let fileName = URL(string: ipaUrl)?.lastPathComponent ?? "app.ipa"
        let nameEncoded = fileName.addingPercentEncoding(withAllowedCharacters: allowed) ?? fileName
        var urlString = template
            .replacingOccurrences(of: "{IPA_ENCODED}", with: encoded)
            .replacingOccurrences(of: "{IPA}", with: ipaUrl)
            // 自定义模板占位符 {url} / {url_encoded}
            .replacingOccurrences(of: "{url_encoded}", with: encoded)
            .replacingOccurrences(of: "{url}", with: ipaUrl)
            .replacingOccurrences(of: "{NAME_ENCODED}", with: nameEncoded)
        urlString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString) else {
            copy(ipaUrl)
            completion("模板拼出的链接不合法，已复制直链")
            return
        }
        UIApplication.shared.open(url, options: [:]) { success in
            DispatchQueue.main.async {
                if success {
                    completion("已交给 \(option.name) 安装")
                } else {
                    copy(ipaUrl)
                    completion("没唤起 \(option.name)（可能没装），直链已复制")
                }
            }
        }
    }

    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}

/// 系统分享面板：把本机已下载的 IPA 文件分享给 LCSign 等签名器本地导入，
/// 不让签名器自己去下 GitHub 直链（直连易断，-1005）。
extension URL: Identifiable { public var id: String { absoluteString } }

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    /// 分享结束回调：completed=true 表示用户选了目标（如 LCSign），取消为 false
    var onComplete: ((Bool) -> Void)? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onComplete?(completed)
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
