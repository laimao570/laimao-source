#!/usr/bin/env python3
"""自动收录：定期用 GitHub + Gitee 搜索找带 IPA Release 的 iOS 开源应用，写入赖猫目录。

- GitHub Actions 每 2 小时跑一次（.github/workflows/collect-catalog.yml），也可手动触发。
- 筛选门槛（洋洋哥哥 2027-01-02 新规矩）：只要是 iOS 且有 IPA 包就收录，
  不再卡开源/星标/fork/活跃期；近 10 个 Release 里有 .ipa 资产
  （100KB–500MB，只看最新一个会漏掉最新版只发源码、上一版带 IPA 的仓库）。
  .tipa（TrollStore专用）也收，名称/简介标注 TrollStore专用、普通签名装不了。
- 2026-12-31 放宽（上一轮上限 30 只收 9 条）：搜索翻页（每页 100、翻到
  第 2 页 + 按更新排序再扫一轮）、查询带 pushed 日期过滤不让老仓库占位、
  扩查询词到浏览器/邮件/照片/笔记等品类、分类上限顶满后放宽回填
  （签名类仍限量），并打印拒绝原因统计方便补报。
- 图标只取仓库里的真 App 图标（AppIcon 槽位），找不到置空走字母牌，
  绝不用作者头像（avatars.githubusercontent.com）。
- 按仓库/名称去重：已有条目不重复加（版本/大小由 sync_catalog.py 每 6 小时更新），
  新条目标注 collectedAt 收录日期。单次最多新增约 30 条（洋洋哥哥 2026-12-31 定），分类均衡、签名类限量。
- Token 用环境变量 GITHUB_TOKEN（Actions 自动注入）；Gitee 可选 GITEE_TOKEN（仓库 Secrets，未配则匿名查，失败跳过不挡 GitHub）。只用标准库。
"""

import base64
import json
import re
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
import io
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG_PATH = ROOT / "data" / "catalog.json"
API = "https://api.github.com"

MIN_STARS = 0
ACTIVE_DAYS = 3650
MAX_CHECKED_PER_RUN = 700  # 单轮最多深查候选数，防 API 额度烧光
MAX_ADD_PER_RUN = 30
GITEE_RESERVE = 5  # 给 Gitee 留的名额，GitHub 先收满 25
# 单轮各分类上限：签名类限量，影音/阅读/游戏/工具/社交均衡
CATEGORY_CAPS = {"签名与容器": 30, "影音": 30, "阅读": 30, "游戏": 30, "工具": 30, "社交": 30, "其他": 30}  # 新规矩不卡分类
# 严格分类收不满约30时放宽回填（签名类仍限量，目录里签名类已经最多）
RELAXED_CAPS = dict(CATEGORY_CAPS)
REJECTS = {}  # 拒绝原因统计，跑完打印，补报为什么没收满
# 黑名单（小写 full_name）：已从目录剔除、禁止自动收录再加回的仓库
BLOCKED_REPOS = {"ycj3/sideload-apps"}


def reject(reason):
    REJECTS[reason] = REJECTS.get(reason, 0) + 1
MIN_IPA_BYTES = 100_000
MAX_IPA_BYTES = 500_000_000

# 按分类扩大的搜索词：影音/阅读/游戏/工具/社交优先，签名类只留一条
QUERIES = [
    "ios music player swift",
    "ios video player bilibili youtube client",
    "ios podcast audio player",
    "ios anime bangumi client",
    "ios tv live streaming player",
    "ios manga reader comic",
    "ios novel ebook reader",
    "ios rss reader news client",
    "ios pdf reader document",
    "ios emulator game retro",
    "ios game swiftui",
    "ios browser webkit client",
    "ios mail email client",
    "ios photo gallery editor",
    "ios notes markdown editor",
    "ios weather calendar todo",
    "ios password manager vault",
    "ios download manager files",
    "iphone client swift ios",
    "ios chat telegram discord client",
    "ios social mastodon twitter client",
    "ios terminal shell utility tool",
    "ios vpn proxy network tool",
    "ios file manager downloader",
    "ios app swiftui ipa",
    "ios ipa sideload",
    "topic:ios swiftui app",
    "topic:iphone-app swift",
    "ios 播放器 音乐 视频",
    "ios 阅读 漫画 小说",
    "ios 工具 浏览器 下载",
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
              "tool", "utility", "vpn", "proxy", "terminal", "debug", "shell", "browser", "mail",
               "photo", "notes", "weather", "password", "calendar", "todo", "pdf", "document"]),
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
    """仓库内深挖真 App 图标：AppIcon/Assets/ic_launcher/logo/icon 文件；
    排除截图/横幅/徽章；找不到返回 None（字母牌），不用作者头像。"""
    tree = github_get(f"/repos/{repo}/git/trees/{branch}?recursive=1")
    if not tree:
        return None
    paths = [t.get("path", "") for t in tree.get("tree", []) if t.get("type") == "blob"]
    bad = ("screenshot", "preview", "banner", "badge", "screen", "demo", "mockup")
    def score(p):
        low = p.lower(); name = low.rsplit("/", 1)[-1]
        if not low.endswith((".png", ".jpg", ".jpeg")) or any(x in low for x in bad):
            return -1
        s = 0
        if "appicon" in low: s += 50
        if "ic_launcher" in low: s += 45
        if "assets.xcassets" in low: s += 30
        if name.startswith(("icon", "logo", "app-icon", "app_icon")): s += 35
        if "1024" in name: s += 20
        if name in ("icon.png", "logo.png", "appicon.png"): s += 15
        return s
    hits = [(score(p), p) for p in paths]
    hits = [(s, p) for s, p in hits if s >= 35]
    if not hits:
        # README 头图兜底：第一个非徽章/非截图的 img（如 EnSign assets/icons/yaolan.png）
        for readme in [p for p in paths if p.lower().startswith("readme") and p.lower().endswith(".md")]:
            try:
                req = urllib.request.Request(f"https://raw.githubusercontent.com/{repo}/{branch}/" + urllib.parse.quote(readme))
                text = urllib.request.urlopen(req, timeout=20).read().decode("utf-8", "ignore")
            except Exception:
                continue
            for m in re.finditer(r'<img[^>]+src="([^"]+)"|!\[[^\]]*\]\(([^)]+)\)', text):
                src = (m.group(1) or m.group(2) or "").strip()
                low = src.lower()
                if src.startswith("http") or any(x in low for x in bad) or "shields.io" in low:
                    continue
                if low.endswith((".png", ".jpg", ".jpeg")):
                    return f"https://raw.githubusercontent.com/{repo}/{branch}/" + urllib.parse.quote(src.lstrip("./"))
        return None
    hits.sort(key=lambda x: (-x[0], len(x[1])))
    return f"https://raw.githubusercontent.com/{repo}/{branch}/" + urllib.parse.quote(hits[0][1])


ICON_DIR = ROOT / "data" / "icons"
def extract_ipa_icon(name, download_url):
    """仓库无图标时从 IPA 包内提取真 AppIcon 托管到 data/icons/（Actions 提交）。
    封面铁规（2027-01-02）：收录必须带真图标，不用字母牌冒充。"""
    if not download_url:
        return None
    try:
        req = urllib.request.Request(download_url, headers={"User-Agent": "laimao-source-collect"})
        data = urllib.request.urlopen(req, timeout=120).read()
        z = zipfile.ZipFile(io.BytesIO(data))
        cands = []
        for info in z.infolist():
            low = info.filename.lower(); base = low.rsplit("/", 1)[-1]
            if ".app/" not in low or not base.endswith(".png"):
                continue
            score = (50 if "appicon" in base else 0) + (40 if base.startswith("icon") else 0) \
                + (30 if "1024" in base else 0) + (20 if "@3x" in base else 0) + (10 if "@2x" in base else 0)
            if any(x in base for x in ("launch", "splash", "placeholder")):
                score -= 50
            cands.append((score, info.file_size, info.filename))
        if not cands:
            return None
        cands.sort(reverse=True)
        slug = re.sub(r"[^A-Za-z0-9]+", "-", name).strip("-").lower() or "app"
        ICON_DIR.mkdir(parents=True, exist_ok=True)
        (ICON_DIR / f"{slug}.png").write_bytes(z.read(cands[0][2]))
        return f"https://raw.githubusercontent.com/laimao570/laimao-source/main/data/icons/{slug}.png"
    except Exception as exc:
        print(f"  ! IPA 图标提取失败 {name}: {exc}", file=sys.stderr)
        return None


def apply_icon_backfill():
    """洋洋哥哥 2027-01-02 批准回填 37 个图标（WCLab 保留无图、Dopamine 保留旧图）。
    连接器推不了二进制 PNG，图标以 base64 文本存 scripts/icon_backfill.json，
    Actions 里解码写成真 PNG；已是真 PNG 且内容一致则不改（幂等）。"""
    path = ROOT / "scripts" / "icon_backfill.json"
    if not path.exists():
        return 0
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        print(f"  ! icon_backfill.json 读取失败: {exc}", file=sys.stderr)
        return 0
    ICON_DIR.mkdir(parents=True, exist_ok=True)
    changed = 0
    for name, b64 in sorted(data.items()):
        if "/" in name or not name.endswith(".png"):
            continue
        raw = base64.b64decode(b64)
        f = ICON_DIR / name
        if not f.exists() or f.read_bytes() != raw:
            f.write_bytes(raw)
            changed += 1
    # 通用自愈：data/icons 里任何 base64 文本冒充 PNG 的文件就地解码
    for f in sorted(ICON_DIR.glob("*.png")):
        raw = f.read_bytes()
        if raw[:8] != b"\x89PNG\r\n\x1a\n":
            try:
                decoded = base64.b64decode(raw.strip(), validate=True)
            except Exception:
                continue
            if decoded[:8] == b"\x89PNG\r\n\x1a\n":
                f.write_bytes(decoded)
                changed += 1
    if changed:
        print(f"图标回填/自愈写入真 PNG {changed} 个")
    return changed


def commit_icons_in_actions():
    """workflow 提交步只 add catalog.json，图标二进制由脚本在 Actions 内自己提交推送。"""
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return
    def git(*args):
        return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)
    git("config", "user.name", "github-actions[bot]")
    git("config", "user.email", "41898282+github-actions[bot]@users.noreply.github.com")
    git("add", "data/icons", "data/catalog.json")
    if git("diff", "--cached", "--quiet").returncode == 0:
        return
    if git("commit", "-m", "fix: backfill 37 app icons as real PNG").returncode != 0:
        print("  ! 图标提交失败", file=sys.stderr)
        return
    for i in range(1, 4):
        if git("pull", "--rebase", "origin", "main").returncode == 0 and git("push").returncode == 0:
            print(f"图标推送成功（第 {i} 次）")
            return
        git("rebase", "--abort")
        time.sleep(10)
    print("  ! 图标推送失败：3 次重试仍撞车", file=sys.stderr)


def label_tipa(entry):
    if str(entry.get("downloadUrl") or "").lower().endswith(".tipa"):
        if "TrollStore专用" not in entry.get("name", ""):
            entry["name"] = f"{entry['name']}（TrollStore专用）"
        entry["summary"] = ("【TrollStore专用】" + (entry.get("summary") or "") + "，需 TrollStore 安装，普通签名装不了")[:120]
    return entry


def latest_ipa(repo: str):
    """扫近 10 个 Release 找第一个带 IPA 的（只看 latest 会漏：最新版
    只发源码/说明、上一版才带 IPA 的仓库很多）。"""
    releases = github_get(f"/repos/{repo}/releases?per_page=10")
    if not isinstance(releases, list) or not releases:
        reject("无Release")
        return None
    for release in releases:
        if release.get("draft"):
            continue
        ipas = [
            a for a in release.get("assets", [])
            if str(a.get("name", "")).lower().endswith((".ipa", ".tipa"))
            and MIN_IPA_BYTES <= int(a.get("size") or 0) <= MAX_IPA_BYTES
        ]
        if not ipas:
            continue
        asset = ipas[0]
        tag = str(release.get("tag_name") or "").strip()
        return {
            "version": tag[1:] if tag[:1] in ("v", "V") else tag,
            "sizeBytes": asset.get("size"),
            "downloadUrl": asset.get("browser_download_url"),
            "updatedAt": str(release.get("published_at") or "")[:10] or None,
        }
    reject("近10个Release无IPA")
    return None

GITEE_API = "https://gitee.com/api/v5"
# Gitee 搜索限流严（403）：只留核心词、每词只翻第 1 页，降低请求量
GITEE_QUERIES = ["ios 播放器", "ios 阅读", "ios 音乐", "ios 工具", "ios ipa"]
GITEE_BLOCKED = False  # 本轮遇 403 立刻停 Gitee，不再重试
GITEE_MIN_STARS = 0


def gitee_get(path: str):
    sep = "&" if "?" in path else "?"
    token = os.environ.get("GITEE_TOKEN", "").strip()
    url = GITEE_API + path + (f"{sep}access_token={urllib.parse.quote(token)}" if token else "")
    global GITEE_BLOCKED
    if GITEE_BLOCKED:
        return None
    request = urllib.request.Request(url, headers={"User-Agent": "laimao-source-catalog-collect"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        try:
            body = exc.read().decode("utf-8", "replace")[:500]
        except Exception:
            body = ""
        print(f"  ! Gitee GET {path} HTTP {exc.code}，返回：{body}", file=sys.stderr)
        if exc.code == 403:
            GITEE_BLOCKED = True
            print("  ! Gitee 403，本轮停止 Gitee 收录，不重试", file=sys.stderr)
        return None
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"  ! Gitee GET {path} 失败（跳过）：{exc}", file=sys.stderr)
        return None


def gitee_latest_ipa(repo: str):
    releases = gitee_get(f"/repos/{repo}/releases?per_page=10")
    if not isinstance(releases, list) or not releases:
        return None
    for release in releases:
        found = _gitee_release_ipa(repo, release)
        if found:
            return found
    return None


def _gitee_release_ipa(repo: str, release):
    if not isinstance(release, dict) or not release.get("id"):
        return None
    files = gitee_get(f"/repos/{repo}/releases/{release['id']}/attach_files")
    if not isinstance(files, list):
        return None
    for asset in files:
        name = str(asset.get("name") or "")
        size = int(asset.get("size") or 0)
        url = asset.get("browser_download_url") or asset.get("download_url")
        if name.lower().endswith((".ipa", ".tipa")) and url and (not size or MIN_IPA_BYTES <= size <= MAX_IPA_BYTES):
            tag = str(release.get("tag_name") or "").strip()
            return {
                "version": tag[1:] if tag[:1] in ("v", "V") else tag,
                "sizeBytes": size or None,
                "downloadUrl": url,
                "updatedAt": str(release.get("created_at") or "")[:10] or None,
            }
    return None


def collect_gitee(apps, known_repos, known_names, cutoff, added, added_by_category, caps=None):
    caps = caps or CATEGORY_CAPS
    """Gitee 收录：repo 字段加 gitee: 前缀区分来源，下载直链照常可用。"""
    for query in GITEE_QUERIES:
        if len(added) >= MAX_ADD_PER_RUN:
            break
        q = urllib.parse.quote(query)
        result = []
        _r = gitee_get(f"/search/repositories?q={q}&per_page=100&page=1&sort=stars_count&order=desc")
        if GITEE_BLOCKED:
            return
        if isinstance(_r, list):
            result.extend(_r)
        for repo_info in result:
            if GITEE_BLOCKED:
                return
            if len(added) >= MAX_ADD_PER_RUN:
                break
            repo = repo_info.get("full_name") or ""
            name = repo_info.get("name") or ""
            if repo.lower() in BLOCKED_REPOS:
                reject("黑名单")
                continue
            if not repo or f"gitee:{repo.lower()}" in known_repos or name.lower() in known_names:
                continue
            category = classify(repo_info)
            if added_by_category.get(category, 0) >= caps.get(category, 4):
                reject(f"分类顶满:{category}")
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
                "iconUrl": extract_ipa_icon(name, ipa["downloadUrl"]),
                "minOS": None,
                "name": name,
                "repo": f"gitee:{repo}",
                "sizeBytes": ipa["sizeBytes"],
                "stars": repo_info.get("stargazers_count"),
                "summary": (repo_info.get("description") or "")[:80],
                "updatedAt": ipa["updatedAt"],
                "version": ipa["version"],
            }
            apps.append(label_tipa(entry))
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
    icons_changed = 0 if dry_run else apply_icon_backfill()
    # 回填现有目录无图标条目（深挖仓库图标，确实没有才字母牌）
    backfilled = []
    if not dry_run:
        for app in [a for a in apps if not a.get("iconUrl")]:  # 全量回填，不再每轮只补10条
            repo = app.get("repo") or ""
            if app.get("iconUrl") or "/" not in repo or repo.startswith("gitee:"):
                continue
            info = github_get(f"/repos/{repo}")
            icon = find_icon(repo, (info or {}).get("default_branch") or "main") or extract_ipa_icon(app.get("name") or repo, app.get("downloadUrl"))
            if icon:
                app["iconUrl"] = icon; backfilled.append(app.get("name"))
        if backfilled:
            print(f"回填图标 {len(backfilled)} 条：{', '.join(backfilled)}")

    # 自愈：data/icons 里若是 base64 文本（连接器推不了二进制），重新提取真 PNG
    if not dry_run and ICON_DIR.exists():
        for app in apps:
            url = app.get("iconUrl") or ""
            if "/data/icons/" in url:
                f = ICON_DIR / url.rsplit("/", 1)[-1]
                if not f.exists() or f.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
                    if extract_ipa_icon(app.get("name") or "", app.get("downloadUrl")):
                        print(f"图标自愈 {app.get('name')}")
    search_cache = {}
    cutoff_date = cutoff.date().isoformat()

    def search_page(query, page, sort):
        key = (query, page, sort)
        if key in search_cache:
            return search_cache[key]
        q = urllib.parse.quote(
            f"{query} stars:>={MIN_STARS}")
        result = github_get(
            f"/search/repositories?q={q}&sort={sort}&order=desc&per_page=100&page={page}")
        # 搜索接口限流：带令牌 30 次/分、匿名 10 次/分，主动间隔防 403 整轮丢弃
        time.sleep(2.2 if os.environ.get("GITHUB_TOKEN", "").strip() else 6.5)
        items = (result or {}).get("items", []) if isinstance(result, dict) else []
        if result is None:
            reject("搜索接口失败/限流")
        search_cache[key] = items
        return items

    def collect_github(limit, caps=None):
        caps = caps or CATEGORY_CAPS
        # 三轮扫描：热门第1页 -> 热门第2页 -> 按最近更新第1页。
        # 只扫热门第1页30条是上一轮只收9条的主因：头部全是已收录/无IPA的老仓库。
        rounds = [(1, "stars"), (2, "stars"), (1, "updated"), (3, "stars"), (2, "updated"), (4, "stars")]
        for page, sort in rounds:
            for query in QUERIES:
                if len(added) >= limit or len(checked_repos) >= MAX_CHECKED_PER_RUN:
                    return
                for repo_info in search_page(query, page, sort):
                    if len(added) >= limit or len(checked_repos) >= MAX_CHECKED_PER_RUN:
                        return
                    repo = repo_info.get("full_name") or ""
                    name = repo_info.get("name") or ""
                    if repo.lower() in BLOCKED_REPOS:
                        reject("黑名单")
                        continue
                    if not repo or repo.lower() in known_repos or name.lower() in known_names:
                        reject("已收录/重名")
                        continue
                    if repo.lower() in checked_repos:
                        continue
                    category = classify(repo_info)
                    if added_by_category.get(category, 0) >= caps.get(category, 4):
                        reject(f"分类顶满:{category}")
                        continue
                    checked_repos.add(repo.lower())
                    ipa = latest_ipa(repo)
                    if not ipa:
                        continue
                    icon = find_icon(repo, repo_info.get("default_branch") or "main") or extract_ipa_icon(name, ipa["downloadUrl"])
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
                    apps.append(label_tipa(entry))
                    added.append(name)
                    added_by_category[category] = added_by_category.get(category, 0) + 1
                    known_repos.add(repo.lower())
                    known_names.add(name.lower())
                    print(f"+ 收录 {name} ({repo}) {ipa['version']} [{entry['category']}]")

    collect_github(MAX_ADD_PER_RUN - GITEE_RESERVE)
    collect_gitee(apps, known_repos, known_names, cutoff, added, added_by_category)
    if len(added) < MAX_ADD_PER_RUN:  # Gitee 未收满预留名额时 GitHub 回填到约30
        collect_github(MAX_ADD_PER_RUN)
    if len(added) < MAX_ADD_PER_RUN:  # 分类顶满收不满时放宽分类回填（签名类仍限量）
        print(f"严格分类只收 {len(added)} 条，放宽分类上限回填到约 {MAX_ADD_PER_RUN}")
        collect_github(MAX_ADD_PER_RUN, caps=RELAXED_CAPS)
        if len(added) < MAX_ADD_PER_RUN:
            collect_gitee(apps, known_repos, known_names, cutoff, added,
                          added_by_category, caps=RELAXED_CAPS)
    print(f"本次新增 {len(added)} 条，分类分布 {added_by_category}：{added}")
    print(f"深查候选 {len(checked_repos)} 个，拒绝原因统计：{REJECTS}")
    if dry_run:
        print("dry-run：未写回")
        return 0
    if added or backfilled or icons_changed:
        CATALOG_PATH.write_text(
            json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        print("catalog.json 已更新")
    commit_icons_in_actions()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
