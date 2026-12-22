# 一下软件源

dou一下、抖两下、guo一下、pin一下 的统一苹果软件源，一个链接订阅全部，只保留各应用最新版。兼容 AltStore / SideStore / 全能签等软件源格式。

## 订阅链接

```
https://raw.githubusercontent.com/laimao570/yixia-source/main/source.json
```

在签名工具里添加软件源，粘贴上面的链接即可。

## 包含应用

| 应用 | 版本 | 说明 |
|---|---|---|
| dou一下 | 1.3.8 | 多种方式刷抖音 · Netflix / Bilibili / YouTube 三布局 |
| 抖两下 | 1.0.1 | 多种方式刷抖音 · 兼容 iOS 15 |
| guo一下 | 1.0.0 | 红果短剧客户端，三布局首页，基于 GuoDuo 修改 |
| pin一下 | 1.0.0 | 收藏刷货，三布局刷自己存的货，点开跳官方下单 |

安装包来自各应用仓库的 GitHub Releases，为未签名 IPA，需要自备证书签名后安装。非官方应用，仅供个人学习交流。

## 怎么加新软件 / 更新版本

源数据维护在 `apps.json`，`source.json` 由脚本生成，不要直接改 `source.json`。

1. 打开 `apps.json`，在 `apps` 数组里加一条（新软件）或改已有条目的 `version` / `versionDate` / `versionDescription` / `downloadURL` / `size`（发新版）。字段照现有条目抄：
   - `name` 应用名，`bundleIdentifier` 必须与 IPA 包内一致
   - `version` 版本号，`versionDate` 发布时间（ISO 8601，如 `2026-12-22T03:36:01Z`）
   - `downloadURL` IPA 直链（GitHub Release 资产链接）
   - `iconURL` 图标直链，`size` IPA 字节数（字符串）
   - `subtitle` / `localizedDescription` / `versionDescription` 介绍与更新说明
2. 运行生成脚本（会自动补 AltStore 的 `versions` 数组并校验必填字段）：

   ```sh
   python3 generate.py
   ```

3. 把 `apps.json` 和 `source.json` 一起提交推送到 `main`，订阅端刷新即可看到。

后续自用软件（如源一下）发布后，同样在 `apps.json` 加一条即可加入统一源。
