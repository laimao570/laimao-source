#!/usr/bin/env python3
"""同步赖猫目录：读 data/catalog.json 里每条的 repo 字段，
查 GitHub 仓库星标 + 最新 Release 的 IPA asset，
更新 version / sizeBytes / downloadUrl / stars / updatedAt 后写回。

- GitHub Actions 每 6 小时跑（.github/workflows/sync-catalog.yml）。
- Token 用环境变量 GITHUB_TOKEN（Actions 自动注入），没有也能跑（限额低）。
- 任何一条失败都保留旧值，绝不清空；全部失败也不报错退出（不挡流水线）。
- 只用标准库。
"""

import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG_PATH = ROOT / "data" / "catalog.json"
API = "https://api.github.com"


def github_get(path: str):
    """GET GitHub API，失败返回 None（调用方保留旧值）。"""
    request = urllib.request.Request(
        API + path,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "laimao-source-catalog-sync",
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


def pick_ipa_asset(assets, app_name: str, prefer_tipa: bool = False):
    """挑 IPA/TIPA asset：TrollStore专用条目只挑 .tipa，其余优先 .ipa。"""
    exts = (".tipa",) if prefer_tipa else (".ipa", ".tipa")
    ipas = [a for a in assets if str(a.get("name", "")).lower().endswith(exts)]
    if not prefer_tipa:
        plain = [a for a in ipas if str(a.get("name", "")).lower().endswith(".ipa")]
        if plain:
            ipas = plain
    if not ipas:
        return None
    lowered = (app_name or "").lower()
    for asset in ipas:
        if lowered and lowered in str(asset.get("name", "")).lower():
            return asset
    return ipas[0]


def gitee_get(path: str):
    token = os.environ.get("GITEE_TOKEN", "").strip()
    sep = "&" if "?" in path else "?"
    url = "https://gitee.com/api/v5" + path + (f"{sep}access_token={urllib.parse.quote(token)}" if token else "")
    request = urllib.request.Request(url, headers={"User-Agent": "laimao-source-catalog-sync"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        print(f"  ! Gitee GET {path} 失败（保留旧值）：{exc}", file=sys.stderr)
        return None


def sync_gitee_entry(entry: dict, repo: str) -> bool:
    changed = False
    info = gitee_get(f"/repos/{repo}")
    if isinstance(info, dict) and isinstance(info.get("stargazers_count"), int):
        if entry.get("stars") != info["stargazers_count"]:
            entry["stars"] = info["stargazers_count"]; changed = True
    release = gitee_get(f"/repos/{repo}/releases/latest")
    if isinstance(release, dict) and release.get("id"):
        files = gitee_get(f"/repos/{repo}/releases/{release['id']}/attach_files")
        if isinstance(files, list):
            for asset in files:
                if str(asset.get("name") or "").lower().endswith((".tipa",) if str(entry.get("downloadUrl") or "").lower().endswith(".tipa") else (".ipa", ".tipa")):
                    tag = str(release.get("tag_name") or "").strip()
                    updates = {}
                    if tag: updates["version"] = tag[1:] if tag[:1] in ("v","V") else tag
                    if isinstance(asset.get("size"), int) and asset["size"]: updates["sizeBytes"] = asset["size"]
                    url = asset.get("browser_download_url") or asset.get("download_url")
                    if url: updates["downloadUrl"] = url
                    published = str(release.get("created_at") or "")[:10]
                    if published: updates["updatedAt"] = published
                    for k,v in updates.items():
                        if entry.get(k) != v: entry[k]=v; changed=True
                    break
    return changed


def sync_entry(entry: dict) -> bool:
    """同步一条，返回是否有变化。失败保留旧值。"""
    repo = (entry.get("repo") or "").strip()
    if not repo or "/" not in repo:
        print(f"- {entry.get('name')}: 无 repo，跳过")
        return False
    print(f"- {entry.get('name')} ({repo})")
    if repo.startswith("gitee:"):
        return sync_gitee_entry(entry, repo[len("gitee:"):])
    changed = False

    repo_info = github_get(f"/repos/{repo}")
    if repo_info and isinstance(repo_info.get("stargazers_count"), int):
        if entry.get("stars") != repo_info["stargazers_count"]:
            entry["stars"] = repo_info["stargazers_count"]
            changed = True

    release = github_get(f"/repos/{repo}/releases/latest")
    if release:
        tag = str(release.get("tag_name") or "").strip()
        version = tag[1:] if tag[:1] in ("v", "V") else tag
        asset = pick_ipa_asset(release.get("assets") or [], entry.get("name", ""), str(entry.get("downloadUrl") or "").lower().endswith(".tipa"))
        published = str(release.get("published_at") or "")[:10]  # YYYY-MM-DD
        updates = {}
        if version:
            updates["version"] = version
        if asset:
            if isinstance(asset.get("size"), int):
                updates["sizeBytes"] = asset["size"]
            if asset.get("browser_download_url"):
                updates["downloadUrl"] = asset["browser_download_url"]
        if published:
            updates["updatedAt"] = published
        for key, value in updates.items():
            if entry.get(key) != value:
                entry[key] = value
                changed = True
    return changed


def main() -> int:
    dry_run = "--dry-run" in sys.argv
    catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
    apps = catalog.get("apps", []) if isinstance(catalog, dict) else catalog
    any_changed = False
    for entry in apps:
        if isinstance(entry, dict):
            any_changed = sync_entry(entry) or any_changed
    if dry_run:
        print(json.dumps(catalog, ensure_ascii=False, indent=2))
        print("dry-run：未写回")
        return 0
    if any_changed:
        CATALOG_PATH.write_text(
            json.dumps(catalog, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print("catalog.json 已更新")
    else:
        print("无变化，不写回")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
