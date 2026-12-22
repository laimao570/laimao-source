#!/usr/bin/env python3
"""由 apps.json 生成统一软件源 source.json（AltStore / 全能签兼容）。

加新软件：在 apps.json 的 apps 数组里加一条（字段照现有条目抄），
然后运行 `python3 generate.py`，把 apps.json 与 source.json 一起提交推送即可。
"""
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
REQUIRED = ["name", "bundleIdentifier", "version", "versionDate",
            "versionDescription", "downloadURL", "iconURL", "size"]


def main() -> int:
    cfg = json.loads((HERE / "apps.json").read_text(encoding="utf-8"))
    apps = cfg["apps"]
    seen = set()
    for app in apps:
        missing = [k for k in REQUIRED if not str(app.get(k, "")).strip()]
        if missing:
            print(f"缺少字段 {missing}: {app.get('name', '?')}", file=sys.stderr)
            return 1
        if app["bundleIdentifier"] in seen:
            print(f"bundleIdentifier 重复: {app['bundleIdentifier']}", file=sys.stderr)
            return 1
        seen.add(app["bundleIdentifier"])
        # AltStore 新格式 versions 数组（全能签读顶层 version 字段，两者并存）
        app["versions"] = [{
            "version": app["version"],
            "date": app["versionDate"],
            "localizedDescription": app["versionDescription"],
            "downloadURL": app["downloadURL"],
            "size": int(app["size"]),
        }]
    source = dict(cfg["source"])
    source.update({"payURL": "", "unlockURL": "", "apps": apps, "news": []})
    out = HERE / "source.json"
    out.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n",
                   encoding="utf-8")
    print(f"已生成 {out}，共 {len(apps)} 个应用："
          + "、".join(f"{a['name']} {a['version']}" for a in apps))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
