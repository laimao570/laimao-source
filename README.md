<p align="center">
  <img src="https://raw.githubusercontent.com/laimao570/laimao-source/main/cover.jpg" width="120" alt="赖猫软件源" />
</p>

<h1 align="center">赖猫软件源</h1>
<p align="center">赖猫自用软件源 · 开源应用与侧载雷达</p>

把散落在软件源、GitHub Releases 里的应用聚到一处：能搜、能收藏追更、有新版第一时间知道，点一下就交给自己常用的签名器安装。零服务器、不用登录、数据只存本机。iOS 16+，iPhone / iPad。

## 功能

- **发现**：赖猫精选（预置赖猫软件源条目，含 Meowlody、Meowdrama）+ 开源库热度雷达；排序可切综合推荐 / 最近更新 / 最多星标。
- **软件源**：预置赖猫软件源；粘贴链接添加任意公开 AltSource / TeleStore / Polaris JSON 源，启停/删除，健康状态点 + 响应耗时，拉取失败保留上次缓存不白屏。
- **搜索**：一处同时搜收藏 / 软件源 / 开源库，中文场景词（如「听歌」「短剧」）也能命中；本地没找到一键切 GitHub 全网搜。
- **收藏追更**：收藏即追更，记住版本，打开 App 用 ETag 条件请求自动核对；有新版置顶更新清单，可标记已更 / 跳过此版 / 暂停追踪。
- **一键转签**：详情页分裂按钮，左点唤起默认签名器，右点 ▾ 切换 LCSign / Feather / SideStore / AltStore / TrollStore / LiveContainer / 自定义安装器；唤起失败自动回退复制直链。签名器模板均来自各工具官方文档/源码核实，未核实者只复制直链、不假装唤起。
- **设置**：默认签名器、自定义安装器模板（占位符 `{url}`）、外观跟随系统（可强制浅/深）、开屏开关、GitHub Token（可选、只存本机、不进备份）、导入/导出 JSON 备份、致谢页。

## 数据流（双目录，GitHub 零服务器）

- **赖猫目录**：本仓库 `data/catalog.json`（含赖猫软件源自己），GitHub Actions 每 2 小时自动收录带 IPA 的开源应用（`collect-catalog.yml`，cron `17 */2 * * *`）、每 6 小时拉各项目 Releases/星标刷新版本后提交回仓库，App 读 raw 链接，界面标签标「赖猫目录」。
- **Polaris 目录**：借用 capbeard/polaris 的公开目录数据，界面标签标「Polaris 目录」。
- **合并规则**：App 端按 bundleId / 仓库去重，同一应用两边都有时赖猫目录优先；来源标签始终可见。
- **软件源**：App 在手机上直接拉订阅源 JSON（ETag 条件请求），解析后本地缓存。本仓库根目录 `source.json` 即预置的赖猫软件源，`cover.jpg` 为源头像/App 图标原图。
- **收藏/设置/备份**：全部存手机本地，导出 JSON 手动迁移。

## 安装

当前版本 **1.1.2**（build 13），在 [Releases](https://github.com/laimao570/laimao-source/releases) 下载 `LaimaoSource-1.1.2-unsigned.ipa`（旧版本保留）。Release 提供**未签名 IPA**，需自备证书签名后安装（可用自己常用的签名器）。本项目不托管 IPA 本体、不提供签名服务/证书、不上架 App Store。第三方源内容由源站负责，界面如实标注来源；用户自加源责任自负。

## 构建

XcodeGen 生成工程后云编译未签名 IPA：

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project LaimaoSource.xcodeproj -scheme LaimaoSource \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

GitHub Actions：`build-ipa.yml` 编译打包未签名 IPA，Release 产物按版本命名（当前 `LaimaoSource-1.1.2-unsigned.ipa`）；`collect-catalog.yml` 每 2 小时自动收录、`sync-catalog.yml` 每 6 小时同步赖猫目录版本与星标。

## 致谢与协议

借鉴开源项目 [capbeard/polaris](https://github.com/capbeard/polaris)（AGPL-3.0）的玩法与信息结构；原生 SwiftUI 自行重写，未复制其代码、素材与文案。本项目按 **AGPL-3.0** 发布，说明见 [LICENSE](LICENSE)。
