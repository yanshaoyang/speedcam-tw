#!/usr/bin/env python3
"""依 GitHub Releases 裡的 iPhone App（ios-* 標籤）產生 AltStore／SideStore 來源 web/altstore.json。"""
import json
import os
import re
import urllib.request

repo = os.environ.get("GITHUB_REPOSITORY", "yanshaoyang/speedcam-tw")
owner, name = repo.split("/")
site = f"https://{owner}.github.io/{name}/"
req = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases?per_page=30",
                             headers={"Accept": "application/vnd.github+json",
                                      "Authorization": f"Bearer {os.environ.get('GH_TOKEN', '')}"})
releases = json.load(urllib.request.urlopen(req, timeout=30))

versions = []
for r in releases:
    m = re.fullmatch(r"ios-(\d+\.\d+\.\d+)-(\d+)", r.get("tag_name", ""))
    ipa = next((a for a in r.get("assets", []) if a["name"].endswith(".ipa")), None)
    if not m or not ipa or r.get("draft"):
        continue
    versions.append({
        "version": m.group(1),
        "buildVersion": m.group(2),
        "date": r["published_at"],
        "localizedDescription": (r.get("body") or "")[:1000],
        "downloadURL": ipa["browser_download_url"],
        "size": ipa["size"],
        "minOSVersion": "16.0",
    })
versions.sort(key=lambda v: int(v["buildVersion"]), reverse=True)
versions = versions[:5]

privacy = {
    "NSLocationWhenInUseUsageDescription": "開車時依目前位置與時速提醒前方的測速照相。",
    "NSLocationAlwaysAndWhenInUseUsageDescription": "鎖螢幕也會繼續提醒。",
}
app = {
    "name": "測速提醒",
    "bundleIdentifier": "io.github.yanshaoyang.speedcam",
    "developerName": owner,
    "subtitle": "台灣測速照相提醒，每天更新官方資料",
    "localizedDescription": "警政署測速執法設置點，每天自動更新。背景執行、藍牙車上音響提醒、音樂不中斷。",
    "iconURL": site + "icon-512.png",
    "tintColor": "#e5383b",
    "category": "utilities",
    "screenshots": [],
    "versions": versions,
    "appPermissions": {"entitlements": [], "privacy": privacy},
}
if versions:  # 舊版格式欄位（SideStore／舊 AltStore 相容）
    v = versions[0]
    app.update(version=v["version"], versionDate=v["date"], versionDescription=v["localizedDescription"],
               downloadURL=v["downloadURL"], size=v["size"])
source = {
    "name": "測速提醒",
    "identifier": f"io.github.{owner}.speedcam.source",
    "subtitle": "個人用測速照相提醒",
    "sourceURL": site + "altstore.json",
    "iconURL": site + "icon-512.png",
    "tintColor": "#e5383b",
    "apps": [app] if versions else [],
    "news": [],
}
os.makedirs("web", exist_ok=True)
with open("web/altstore.json", "w", encoding="utf-8") as f:
    json.dump(source, f, ensure_ascii=False, indent=1)
print(f"AltStore 來源：{len(versions)} 個版本")
