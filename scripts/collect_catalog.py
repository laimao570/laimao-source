#!/usr/bin/env python3
"""自动收录：定期用 GitHub + Gitee 搜索找带 IPA Release 的 iOS 开源应用，写入赖猫目录。

- GitHub Actions 每 2 小时跑一次（.github/workflows/collect-catalog.yml），也可手动触发。
- 筛选门槛：星标 >= 50、近 180 天有推送、非 fork、未归档、
  最新 Release 带 .ipa 资产（100KB–500MB）。
- 图标只取仓库里的真 App 图标（AppIcon 槽位），找不到置空走字母牌，
  绝不用作者头像（avatars.githubusercontent.com）。
- 按仓库/名称去重：已有条目不重复加（版本/大小由 sync_catalog.py 每 6 小时更新），
  新条目标注 collectedAt 收录日期。单次最多新增约 30 条（洋洋哥哥 2026-12-31 定），分类均衡、签名类限量。
- Token 用环境变量 GITHUB_TOKEN（Actions 自动注入）；Gitee 可选 GITEE_TOKEN（仓库 Secrets，未配则匿名查，失败跳过不挡 GitHub）。只用标准库。
"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG_PATH = ROOT / "data" / "catalog.json"
API = "https://api.github.com"

MIN_STARS = 50
ACTIVE_DAYS = 180
MAX_ADD_PER_RUN = 30
GITEE_RESERVE = 5  # 给 Gitee 留的名额，GitHub 先收满 25
# 单轮各分类上限：签名类限量，影音/阅读/游戏/工具/社交均衡
CATEGORY_CAPS = {"签名与容器": 4, "影音": 7, "阅读": 6, "游戏": 6, "工具": 6, "社交": 5, "其他": 4}
MIN_IPA_BYTES = 100_000
MAX_IPA_BYTES = 500_000_000

# 按分类扩大的搜索词：影音/阅读/游戏/工具/社交优先，签名类只留一条
QUERIES = [
    "ios music player swift",
    "ios video player bilibili youtube client",
    "ios podcast audio player",
    "ios manga reader comic",
    "ios novel ebook reader",
    "ios rss reader news client",
    "ios emulator game retro",
    "ios game swiftui",
    "iphone client swift ios",
    "ios chat telegram discord client",
    "ios social mastodon twitter client",
    "ios terminal shell utility tool",
    "ios vpn proxy network tool",
    "ios file manager downloader",
    "ios app swiftui ipa",
    "ios ipa sideload",
]

# 与 App 内 AppCategory 同一套七大分类：按仓库 topics/名称/描述关键词自动归类，归不了进其他
CATEGORY_RULES = [
    ("签名与容器", ["签名", "侧载", "安装器", "容器", "巨魔", "越狱", "altstore", "sidestore",
                    "feather", "livecontainer", "trollstore", "lcsign", "sideload", "signer", "jailbreak"]),
    ("游戏", ["游戏", "模拟器", "emulator", "game", "gaming", "ppsspp", "gba", "nds", "snes", "retroarch"]),
    ("社交", ["社交", "聊天", "微博", "微信", "论坛", "chat", "twitter", "telegram", "discord", "mastodon", "social"]),
    ("阅读", ["阅读", "漫画", "小说", "书源", "听书", "manga", "comic", "reader", "novel", "ebook"]),
    ("影音", ["影音", "音乐", "视频", "短剧", "播放器", "直播", "番剧", "影视", "听歌", "电台",
              "bilibili", "youtube", "music", "video", "player", "audio", "podcast", "movie", "anime"]),
    ("工具", ["工具", "代理", "虚拟机", "终端", "调试", "定制", "网盘", "下载器",
              "tool", "utility", "vpn", "proxy", "terminal", "debug", "shell"]),
]


def classify(repo_info) -> str:
    haystack = " ".join([
        repo_info.get("name") or "",
        repo_info.get("description") or "",
        " ".join(repo_info.get("topics") or []),
    ]).lower()
    for category, words in CATEGORY_RULES:
        if any(w in haystack for w in words):
            return category
    return "其他"


def github_get(path: str):
    request = urllib.request.Request(
        API + path,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "laimao-source-catalog-collect",
        },
    )
    token = os.environ.get("GITHUB_TOKEN", "").strip()
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"  ! GET {path} 失败：{exc}", file=sys.stderr)
        return None


def find_icon(repo: str, branch: str):
    """在仓库文件树里找真 App 图标；找不到返回 None（字母牌），不用作者头像。"""
    tree = github_get(f"/repos/{repo}/git/trees/{branch}?recursive=1")
    if not tree:
        return None
    paths = [t.get("path", "") for t in tree.get("tree", [])]
    hits = [p for p in paths if "appicon" in p.lower() and p.lower().endswith(".png")]
    if not hits:
        return None
    preferred = [p for p in hits if "1024" in p] or hits
    path = sorted(preferred, key=len)[0]
    return f"https://raw.githubusercontent.com/{repo}/{branch}/" + urllib.parse.quote(path)


def latest_ipa(repo: str):
    release = github_get(f"/repos/{repo}/releases/latest")
    if not release:
        return None
    ipas = [
        a for a in release.get("assets", [])
        if str(a.get("name", "")).lower().endswith(".ipa")
        and MIN_IPA_BYTES <= int(a.get("size") or 0) <= MAX_IPA_BYTES
    ]
    if not ipas:
        return None
    asset = ipas[0]
    tag = str(release.get("tag_name") or "").strip()
    return {
        "version": tag[1:] if tag[:1] in ("v", "V") else tag,
        "sizeBytes": asset.get("size"),
        "downloadUrl": asset.get("browser_download_url"),
        "updatedAt": str(release.get("published_at") or "")[:10] or None,
    }


GITEE_API = "https://gitee.com/api/v5"
GITEE_QUERIES = ["ios 播放器", "ios 阅读 漫画", "ios 模拟器 游戏", "ios 音乐 视频", "ios 聊天 社交", "ios 工具", "ios ipa", "iphone ios app"]
GITEE_MIN_STARS = 10


def gitee_get(path: str):
    sep = "&" if "?" in path else "?"
    token = os.environ.get("GITEE_TOKEN", "").strip()
    url = GITEE_API + path + (f"{sep}access_token={urllib.parse.quote(token)}" if token else "")
    request = urllib.request.Request(url, headers={"User-Agent": "laimao-source-catalog-collect"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"  ! Gitee GET {path} 失败（跳过）：{exc}", file=sys.stderr)
        return None


def gitee_latest_ipa(repo: str):
    release = gitee_get(f"/repos/{repo}/releases/latest")
    if not isinstance(release, dict) or not release.get("id"):
        return None
    files = gitee_get(f"/repos/{repo}/releases/{release['id']}/attach_files")
    if not isinstance(files, list):
        return None
    for asset in files:
        name = str(asset.get("name") or "")
        size = int(asset.get("size") or 0)
        url = asset.get("browser_download_url") or asset.get("download_url")
        if name.lower().endswith(".ipa") and url and (not size or MIN_IPA_BYTES <= size <= MAX_IPA_BYTES):
            tag = str(release.get("tag_name") or "").strip()
            return {
                "version": tag[1:] if tag[:1] in ("v", "V") else tag,
                "sizeBytes": size or None,
                "downloadUrl": url,
                "updatedAt": str(release.get("created_at") or "")[:10] or None,
            }
    return None


def collect_gitee(apps, known_repos, known_names, cutoff, added, added_by_category):
    """Gitee 收录：repo 字段加 gitee: 前缀区分来源，下载直链照常可用。"""
    for query in GITEE_QUERIES:
        if len(added) >= MAX_ADD_PER_RUN:
            break
        q = urllib.parse.quote(query)
        result = gitee_get(f"/search/repositories?q={q}&per_page=20&sort=stars_count&order=desc")
        if not isinstance(result, list):
            continue
        for repo_info in result:
            if len(added) >= MAX_ADD_PER_RUN:
                break
            repo = repo_info.get("full_name") or ""
            name = repo_info.get("name") or ""
            if not repo or f"gitee:{repo.lower()}" in known_repos or name.lower() in known_names:
                continue
            if repo_info.get("fork"):
                continue
            if int(repo_info.get("stargazers_count") or 0) < GITEE_MIN_STARS:
                continue
            pushed = repo_info.get("pushed_at") or repo_info.get("updated_at") or ""
            try:
                pushed_at = datetime.fromisoformat(str(pushed).replace("Z", "+00:00"))
            except ValueError:
                continue
            if pushed_at.tzinfo is None:
                pushed_at = pushed_at.replace(tzinfo=timezone.utc)
            if pushed_at < cutoff:
                continue
            category = classify(repo_info)
            if added_by_category.get(category, 0) >= CATEGORY_CAPS.get(category, 4):
                continue
            ipa = gitee_latest_ipa(repo)
            if not ipa:
                continue
            entry = {
                "bundleId": None,
                "category": category,
                "collectedAt": date.today().isoformat(),
                "downloadUrl": ipa["downloadUrl"],
                "featured": False,
                "iconUrl": None,
                "minOS": None,
                "name": name,
                "repo": f"gitee:{repo}",
                "sizeBytes": ipa["sizeBytes"],
                "stars": repo_info.get("stargazers_count"),
                "summary": (repo_info.get("description") or "")[:80],
                "updatedAt": ipa["updatedAt"],
                "version": ipa["version"],
            }
            apps.append(entry)
            added.append(name)
            added_by_category[category] = added_by_category.get(category, 0) + 1
            known_repos.add(f"gitee:{repo.lower()}")
            known_names.add(name.lower())
            print(f"+ Gitee 收录 {name} ({repo}) {ipa['version']} [{entry['category']}]")


def main() -> int:
    dry_run = "--dry-run" in sys.argv
    catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
    apps = catalog.get("apps", []) if isinstance(catalog, dict) else catalog
    known_repos = {(a.get("repo") or "").lower() for a in apps}
    known_names = {(a.get("name") or "").lower() for a in apps}
    cutoff = datetime.now(timezone.utc) - timedelta(days=ACTIVE_DAYS)
    added = []
    added_by_category = {}
    checked_repos = set()  # 回填轮不重复查已判定过的仓库，省 API

    def collect_github(limit):
        for query in QUERIES:
            if len(added) >= limit:
                break
            q = urllib.parse.quote(f"{query} stars:>={MIN_STARS} fork:false archived:false")
            result = github_get(f"/search/repositories?q={q}&sort=stars&order=desc&per_page=30")
            if not result:
                continue
            for repo_info in result.get("items", []):
                if len(added) >= limit:
                    break
                repo = repo_info.get("full_name") or ""
                name = repo_info.get("name") or ""
                if not repo or repo.lower() in known_repos or repo.lower() in checked_repos or name.lower() in known_names:
                    continue
                if repo_info.get("fork") or repo_info.get("archived"):
                    continue
                if int(repo_info.get("stargazers_count") or 0) < MIN_STARS:
                    continue
                pushed = repo_info.get("pushed_at") or ""
                try:
                    pushed_at = datetime.fromisoformat(pushed.replace("Z", "+00:00"))
                except ValueError:
                    continue
                if pushed_at < cutoff:
                    continue
                category = classify(repo_info)
                if added_by_category.get(category, 0) >= CATEGORY_CAPS.get(category, 4):
                    continue
                checked_repos.add(repo.lower())
                ipa = latest_ipa(repo)
                if not ipa:
                    continue
                icon = find_icon(repo, repo_info.get("default_branch") or "main")
                entry = {
                    "bundleId": None,
                    "category": category,
                    "collectedAt": date.today().isoformat(),
                    "downloadUrl": ipa["downloadUrl"],
                    "featured": False,
                    "iconUrl": icon,
                    "minOS": None,
                    "name": name,
                    "repo": repo,
                    "sizeBytes": ipa["sizeBytes"],
                    "stars": repo_info.get("stargazers_count"),
                    "summary": (repo_info.get("description") or "")[:80],
                    "updatedAt": ipa["updatedAt"],
                    "version": ipa["version"],
                }
                apps.append(entry)
                added.append(name)
                added_by_category[category] = added_by_category.get(category, 0) + 1
                known_repos.add(repo.lower())
                known_names.add(name.lower())
                print(f"+ 收录 {name} ({repo}) {ipa['version']} [{entry['category']}]")

    collect_github(MAX_ADD_PER_RUN - GITEE_RESERVE)
    collect_gitee(apps, known_repos, known_names, cutoff, added, added_by_category)
    if len(added) < MAX_ADD_PER_RUN:  # Gitee 未收满预留名额时 GitHub 回填到约30
        collect_github(MAX_ADD_PER_RUN)
    print(f"本次新增 {len(added)} 条，分类分布 {added_by_category}：{added}")
    if dry_run:
        print("dry-run：未写回")
        return 0
    if added:
        CATALOG_PATH.write_text(
            json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        print("catalog.json 已更新")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
