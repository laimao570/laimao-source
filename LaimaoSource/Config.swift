import Foundation

/// 全工程唯一的仓库归属配置处。
/// 仓库归属确认/改名后，只改这里的常量，不要在其他文件里散落仓库 URL。
enum AppConfig {
    /// GitHub 账号
    static let repoOwner = "laimao570"

    /// 本 App 所在仓库名（与软件源同仓；赖猫目录 catalog.json 放在该仓库 data/ 下）
    static let appRepoName = "laimao-source"

    /// 赖猫软件源仓库名（预置源 source.json 与头像 cover.jpg 所在仓库）
    static let sourceRepoName = "laimao-source"

    /// 赖猫目录（自有格式，Actions 每 6 小时同步 Releases/星标）
    static var laimaoCatalogURL: URL {
        URL(string: "https://raw.githubusercontent.com/\(repoOwner)/\(appRepoName)/main/data/catalog.json")!
    }

    /// 预置软件源：赖猫软件源
    static var presetSourceURL: URL {
        URL(string: "https://raw.githubusercontent.com/\(repoOwner)/\(sourceRepoName)/main/source.json")!
    }

    /// 软件源头像原图（App 图标与开屏图同源）
    static var coverURL: URL {
        URL(string: "https://raw.githubusercontent.com/\(repoOwner)/\(sourceRepoName)/main/cover.jpg")!
    }

    /// 借用目录数据（界面统一标注「赖猫收录」，致谢见设置页）
    static let polarisCatalogURL = URL(string: "https://raw.githubusercontent.com/capbeard/polaris/main/data/apps/ios.json")!

    static let appName = "赖猫软件源"
    static let slogan = "赖猫自用软件源"
    static let version = "1.1.4"
    static let build = "15"
    /// 本 App 自己的 bundleId，更新检测在源里按它找自己的条目
    static let bundleId = "com.laimao570.source"
    /// 本版更新公告（软件内弹窗+设置里可看，发版时随版本号一起改）
    static let releaseNotes = """
    新增
    · 软件内更新公告：新版弹窗看更新内容，可关闭不再提醒，设置里随时可看
    优化
    · 软件源卡下滑展开看全局，全部卡片完整显示，滑回顶部收起堆叠
    · 卡片过渡弹簧动画，按下缩放回弹，长按拖动排序保留
    """

    /// 当前安装版本（以包内 Info.plist 为准，读不到时用上面的常量）
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? version
    }
    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? build
    }
}
