#!/usr/bin/env python3
"""每天抓警政署「測速執法設置點」(data.gov.tw 7320)，轉成網頁用的 web/data/cameras.json。

- 資料有變才改 cameras.json（repo 只在資料變動時才有 commit）。
- 每次都寫 web/data/status.json（檢查時間、成功與否），不進 git，只隨網頁發佈。
- 抓不到或資料異常時保留舊資料，不覆蓋。
"""
import csv
import hashlib
import io
import json
import os
import re
import sys
import urllib.request
from datetime import datetime, timedelta, timezone

DATASET_ID = "7320"
META_URL = f"https://data.gov.tw/api/v2/rest/dataset/{DATASET_ID}"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, "web", "data")
CAMS = os.path.join(OUT_DIR, "cameras.json")
STATUS = os.path.join(OUT_DIR, "status.json")
TW = timezone(timedelta(hours=8))
UA = "Mozilla/5.0 (compatible; speedcam-tw-updater/1.0)"

# 欄位：官方英文欄名與可能的中文欄名
COLS = {
    "city": ["cityname", "設置縣市", "縣市"],
    "region": ["regionname", "設置市區鄉鎮", "鄉鎮市區", "市區鄉鎮"],
    "addr": ["address", "設置地址", "地址", "設置地點"],
    "lon": ["longitude", "經度", "lng", "lon"],
    "lat": ["latitude", "緯度", "lat"],
    "dir": ["direct", "拍攝方向", "取締方向", "方向"],
    "limit": ["limit", "速限", "限速"],
}

DIRS = {"北": 0, "東北": 45, "東": 90, "東南": 135, "南": 180, "西南": 225, "西": 270, "西北": 315}
_D = "(東北|東南|西北|西南|北|東|南|西)"


def log(msg):
    print(msg, flush=True)


def fetch(url, timeout=60):
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "*/*"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def decode(raw):
    for enc in ("utf-8-sig", "cp950", "big5hkscs"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            pass
    return raw.decode("utf-8", errors="replace")


def find_urls(obj):
    """從 data.gov.tw 詮釋資料找出所有下載網址與格式。"""
    out = []
    if isinstance(obj, dict):
        url = None
        for k, v in obj.items():
            if isinstance(v, str) and v.startswith("http") and ("download" in k.lower() or "accessurl" in k.lower()):
                url = v
        if url:
            fmt = str(obj.get("resourceFormat") or obj.get("format") or "").upper()
            out.append((fmt, url))
        for v in obj.values():
            out += find_urls(v)
    elif isinstance(obj, list):
        for v in obj:
            out += find_urls(v)
    return out


def rows_from_text(text):
    s = text.lstrip()
    if s.startswith("{") or s.startswith("["):
        data = json.loads(s)
        if isinstance(data, dict):  # {"result": {"records": [...]}} 之類
            for key in ("records", "result", "data", "Data"):
                if key in data:
                    data = data[key]
                    if isinstance(data, dict):
                        data = data.get("records", data.get("data", data))
                    break
        if not isinstance(data, list):
            raise ValueError("JSON 裡找不到資料列")
        return [{str(k): ("" if v is None else str(v)) for k, v in r.items()} for r in data if isinstance(r, dict)]
    return list(csv.DictReader(io.StringIO(text)))


def pick(row, key):
    norm = {k.strip().lower().lstrip("﻿"): v for k, v in row.items() if k}
    for name in COLS[key]:
        if name in norm and norm[name] is not None:
            return str(norm[name]).strip()
    return ""


def parse_heading(text):
    """拍攝方向文字 → 行車方向角度（北=0，順時針）。雙向或看不懂回傳 None。"""
    t = re.sub(r"\s", "", text or "")
    if not t or "雙向" in t or "雙方向" in t:
        return None
    heads = set()
    for m in re.finditer(_D + "(?:向|往|至|到|→|->)" + _D, t):
        heads.add(DIRS[m.group(2)])
    if not heads:
        # 只認開頭或「往/向/朝」後面的方向字，避免「往台北方向」被當成往北
        for m in re.finditer("(?:^|(?<=[往向朝]))" + _D + "(?:向|行|下|上|側)?(?=$|[、,，/方線車(（])", t):
            heads.add(DIRS[m.group(1)])
        if not heads and ("北上" in t) != ("南下" in t):
            heads.add(0 if "北上" in t else 180)  # 國道常見寫法
    if len(heads) == 1:
        return heads.pop()
    return None  # 多個方向或看不懂：不過濾方向


def parse_axis(text):
    """方向不明時的道路走向：「南北雙向」→ 0、「東西雙向」→ 90；看不出來回傳 None。"""
    t = re.sub(r"\s", "", text or "")
    ns = "南北" in t or "北南" in t
    ew = "東西" in t or "西東" in t
    if ns != ew:
        return 0 if ns else 90
    return None


def parse_limit(text):
    t = text or ""
    m = re.search(r"小[型客車]*\D{0,3}(\d{2,3})", t)
    if not m:
        m = re.search(r"(\d{2,3})", t)
    v = int(m.group(1)) if m else 0
    return v if 10 <= v <= 130 else 0


def to_float(s):
    try:
        return float(str(s).strip())
    except ValueError:
        return None


def convert(rows):
    cams, seen, bad = [], set(), 0
    for r in rows:
        lat, lon = to_float(pick(r, "lat")), to_float(pick(r, "lon"))
        if lat is not None and lon is not None and lat > 90 and lon < 90:
            lat, lon = lon, lat  # 經緯度填反
        if lat is None or lon is None or not (21.5 <= lat <= 26.6 and 118.0 <= lon <= 122.5):
            bad += 1
            continue
        raw_dir = pick(r, "dir")
        addr = (pick(r, "city") + pick(r, "region") + " " + pick(r, "addr")).strip()
        # 「南向60北向70」：同一點兩個方向速限不同，拆成兩筆
        split = [(DIRS[d], int(v)) for d, v in re.findall(_D + r"向(\d{2,3})", re.sub(r"\s", "", raw_dir))]
        if len(split) < 2:
            split = [(parse_heading(raw_dir), parse_limit(pick(r, "limit")))]
        for head, lim in split:
            key = (round(lat, 5), round(lon, 5), head)
            if key in seen:
                continue
            seen.add(key)
            axis = parse_axis(raw_dir) if head is None else None
            cams.append([round(lat, 6), round(lon, 6), lim, -1 if head is None else head, addr, raw_dir,
                         -1 if axis is None else axis])
    cams.sort(key=lambda c: (c[0], c[1]))
    return cams, bad


def load_rows():
    override = os.environ.get("SOURCE_URL", "").strip()
    if override:
        urls = [("", override)]
    else:
        meta = json.loads(decode(fetch(META_URL)))
        urls = find_urls(meta)
        log(f"詮釋資料找到 {len(urls)} 個下載網址：{urls}")
        rank = {"CSV": 0, "JSON": 1}
        urls.sort(key=lambda u: rank.get(u[0], 2))
    errors = []
    for fmt, url in urls:
        if fmt not in ("", "CSV", "JSON"):
            continue
        try:
            rows = rows_from_text(decode(fetch(url)))
            if rows:
                log(f"使用 {fmt or '?'}：{url}，{len(rows)} 列，欄位：{list(rows[0].keys())}")
                return rows, url
        except Exception as e:  # 換下一個網址
            errors.append(f"{url}: {e}")
    raise RuntimeError("所有下載網址都失敗：" + " | ".join(errors))


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, separators=(",", ":"))
        f.write("\n")


def main():
    now = datetime.now(TW).strftime("%Y-%m-%d %H:%M")
    old = None
    if os.path.exists(CAMS):
        with open(CAMS, encoding="utf-8") as f:
            old = json.load(f)
    status = {"checked": now, "ok": False}
    try:
        rows, url = load_rows()
        cams, bad = convert(rows)
        log(f"有效 {len(cams)} 筆，座標錯誤略過 {bad} 筆，"
            f"有方向 {sum(1 for c in cams if c[3] >= 0)} 筆，有速限 {sum(1 for c in cams if c[2])} 筆")
        old_n = len(old["cams"]) if old else 0
        if len(cams) < 200 or (old_n and len(cams) < old_n * 0.6):
            raise RuntimeError(f"筆數異常（新 {len(cams)}、舊 {old_n}），保留舊資料")
        digest = hashlib.sha1(json.dumps(cams, ensure_ascii=False).encode()).hexdigest()[:12]
        if not old or old.get("hash") != digest:
            write_json(CAMS, {"changed": now, "hash": digest, "source": url, "cams": cams})
            log(f"資料有變動，已更新 cameras.json（{digest}）")
        else:
            log("資料沒有變動")
        status.update(ok=True, count=len(cams))
    except Exception as e:
        status["error"] = str(e)[:300]
        log(f"失敗：{e}")
    write_json(STATUS, status)
    return 0 if status["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
