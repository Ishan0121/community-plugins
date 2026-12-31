#!/usr/bin/env python3
# Adapted from dhrruvsharma/shell:
#   https://github.com/dhrruvsharma/shell/blob/main/quickshell/scripts/manga_server.py
# Copyright (C) 2026 dhrruvsharma
#
# Modified by deadduck-09 in 2026 for the Noctalia Manga Reader: removed the
# QuickShell-era favorites, downloads and on-disk storage code, changed data
# paths to the plugin directory, and added plugin-specific endpoints.
#
# This file is distributed under the GNU General Public License, version 3
# or (at your option) any later version. See the LICENSE file.
"""
Manga backend server for the Noctalia Manga plugin.
Scrapes WeebCentral and serves clean JSON on http://127.0.0.1:5155

Endpoints:
  GET /search?q=<query>&type=<Manga|Manhwa|Manhua>&offset=<n>
  GET /info?id=<series_id>        (id = "SERIESID/Slug-Name")
  GET /pages?chapterId=<id>
  GET /image?url=<encoded_url>    (image proxy for WeebCentral and its CDNs only)
  GET /hot
  GET /latest?page=<n>
  GET /random
  GET /health
"""

import os
import re
import html
import json
import time
import random
import zipfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from socketserver import ThreadingMixIn
from urllib.parse import urlparse, parse_qs, quote
from concurrent.futures import ThreadPoolExecutor

# ── Use curl_cffi for browser-grade TLS fingerprinting (bypasses Cloudflare)
# Provided by the python-curl_cffi package on Arch Linux.
try:
    from curl_cffi.requests import Session as CffiSession
    _USE_CFFI = True
    print("[manga-server] Using curl_cffi (Firefox impersonation)")
except ImportError:
    import requests as _requests_mod
    _USE_CFFI = False
    print("[manga-server] curl_cffi not found, falling back to requests (may timeout on Cloudflare)")

PORT        = 5155
BASE        = "https://weebcentral.com"
COVER_SMALL = "https://temp.compsci88.com/cover/small"
COVER_BASE  = "https://temp.compsci88.com/cover/fallback"
PAGE_LIMIT  = 32
# WeebCentral links are root-relative now ("/series/…"); older markup was absolute
HREF        = r'href="(?:https://weebcentral\.com)?'

# The image proxy only fetches from these domains and their subdomains.
# Chapter pages are served from rotating mirrors. Keep README.md in sync.
IMAGE_DOMAINS = (
    "weebcentral.com",
    "compsci88.com",
    "planeptune.us",
    "lastation.us",
    "lowee.us",
    "leanbox.us",
)
IMAGE_TYPES = {"image/jpeg", "image/png", "image/webp", "image/gif", "image/avif"}

HEADERS = {
    "User-Agent":                "Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0",
    "Accept":                    "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
    "Accept-Language":           "en-US,en;q=0.5",
    "Accept-Encoding":           "gzip, deflate, br",
    "Connection":                "keep-alive",
    "Upgrade-Insecure-Requests": "1",
    "Sec-Fetch-Dest":            "document",
    "Sec-Fetch-Mode":            "navigate",
    "Sec-Fetch-Site":            "none",
    "Sec-Fetch-User":            "?1",
    "DNT":                       "1",
}
SEARCH_HEADERS = {
    **HEADERS,
    "HX-Request":        "true",
    "HX-Target":         "search-results",
    "Sec-Fetch-Dest":    "empty",
    "Sec-Fetch-Mode":    "cors",
    "Sec-Fetch-Site":    "same-origin",
    "X-Requested-With":  "XMLHttpRequest",
}

# One session per thread: the server and _info() fetch concurrently, and a
# shared curl handle intermittently fails the TLS handshake.
_tls = threading.local()


def _session():
    sess = getattr(_tls, "session", None)
    if sess is None:
        if _USE_CFFI:
            sess = CffiSession(impersonate="firefox")
        else:
            sess = _requests_mod.Session()
            sess.headers.update(HEADERS)
        _tls.session = sess
    return sess


def _get(url, headers, timeout, **kwargs):
    """GET with one retry on connection-level errors (TLS resets, timeouts)."""
    try:
        return _session().get(url, headers=headers, timeout=timeout, **kwargs)
    except Exception as e:
        if getattr(e, "response", None) is not None:
            raise
        _tls.session = None
        return _session().get(url, headers=headers, timeout=timeout, **kwargs)


# ── TTL Cache ──────────────────────────────────────────────────────────────

_cache      = {}
_cache_lock = threading.Lock()

TTL_HOT    = 300
TTL_LATEST = 120
TTL_SEARCH = 600
TTL_INFO   = 1800
TTL_PAGES  = 3600


def _cached(key, ttl, fn):
    with _cache_lock:
        entry = _cache.get(key)
    if entry:
        val, expires = entry
        if time.monotonic() < expires:
            return val
    val = fn()
    with _cache_lock:
        _cache[key] = (val, time.monotonic() + ttl)
    return val


# ── Helpers ────────────────────────────────────────────────────────────────

class BlockedURL(Exception):
    pass


def _check_image_url(url):
    u = urlparse(url)
    host = u.netloc.lower()
    # The character check also rejects ports, user@host and backslash tricks
    allowed = (
        u.scheme == "https"
        and re.fullmatch(r"[a-z0-9.-]+", host) is not None
        and any(host == d or host.endswith("." + d) for d in IMAGE_DOMAINS)
    )
    if not allowed:
        print(f"[manga-server] blocked image URL, host: {host!r}")
        raise BlockedURL("URL not allowed")


def fetch(url, extra_headers=None, timeout=30):
    headers = {**HEADERS, **(extra_headers or {})}
    r = _get(url, headers, timeout)
    r.raise_for_status()
    return r.text


def _raw_get(url, timeout=30):
    """Return raw bytes + content-type for image proxy."""
    _check_image_url(url)
    r = _get(url, HEADERS, timeout, allow_redirects=False)
    if r.status_code != 200:  # redirects are refused, not followed
        raise BlockedURL(f"upstream returned {r.status_code}")
    ctype = r.headers.get("Content-Type", "").split(";")[0].strip().lower()
    if ctype not in IMAGE_TYPES:
        raise BlockedURL("upstream is not an image")
    return r.content, ctype


def series_id(full_id):
    return full_id.split("/")[0]


def clean_text(text):
    if not text:
        return ""
    return html.unescape(re.sub(r"<[^>]+>", "", text)).strip()


def proxy_url(img_url):
    return f"http://127.0.0.1:{PORT}/image?url={quote(img_url, safe='')}"


def cover_url(sid):
    return proxy_url(f"{COVER_SMALL}/{sid}.webp")


# ── Search ─────────────────────────────────────────────────────────────────

def search(query, mtype=None, offset=0, sort="Latest Updates", status=None, tag=None, excluded_tags=None, adult="Any", official="Any"):
    key = f"search:{query}:{mtype}:{offset}:{sort}:{status}:{tag}:{excluded_tags}:{adult}:{official}"
    return _cached(key, TTL_SEARCH, lambda: _search(query, mtype, offset, sort, status, tag, excluded_tags, adult, official))


def _search(query, mtype, offset, sort, status=None, tag=None, excluded_tags=None, adult="Any", official="Any"):
    adult_val = adult if adult in ("Any", "True", "False") else "Any"
    official_val = official if official in ("Any", "True", "False") else "Any"
    params = (
        f"text={quote(query)}"
        f"&limit={PAGE_LIMIT}"
        f"&offset={offset}"
        f"&official={quote(official_val)}&adult={quote(adult_val)}&anime_only=any&display_mode=Minimal+Display"
        f"&sort={quote(sort)}"
    )
    if mtype:
        for mt in str(mtype).split(","):
            mt = mt.strip()
            if mt:
                params += f"&included_type={quote(mt)}"
    if status:
        for st in str(status).split(","):
            st = st.strip()
            if st:
                params += f"&included_status={quote(st)}"
    if tag:
        for tg in str(tag).split(","):
            tg = tg.strip()
            if tg:
                params += f"&included_tag={quote(tg)}"
    if excluded_tags:
        for et in str(excluded_tags).split(","):
            et = et.strip()
            if et:
                params += f"&excluded_tag={quote(et)}"

    html     = fetch(f"{BASE}/search/data?{params}", extra_headers=SEARCH_HEADERS)
    articles = re.findall(r"<article[^>]*>(.*?)</article>", html, re.S)

    results = []
    for a in articles:
        href  = re.search(HREF + r'/series/([^"]+)"', a)
        title = re.search(r"<h2[^>]*>([^<]+)</h2>", a)
        if not (href and title):
            continue
        sid  = href.group(1)
        bid  = series_id(sid)
        divs = re.findall(r"<div>([^<]+)</div>", a)
        tags = re.findall(r"<span>([^<,]+),?</span>", a)
        results.append({
            "id":     sid,
            "title":  clean_text(title.group(1)),
            "image":  cover_url(bid),
            "status": clean_text(divs[2]) if len(divs) >= 3 else "",
            "year":   clean_text(divs[1]) if len(divs) >= 2 else "",
            "type":   clean_text(divs[0]) if len(divs) >= 1 else "",
            "tags":   [clean_text(t) for t in tags if clean_text(t)],
        })

    return {
        "results":    results,
        "hasMore":    len(results) >= PAGE_LIMIT,
        "nextOffset": offset + len(results),
    }


# ── Info + Chapters ─────────────────────────────────────────────────────────

def info(full_id):
    return _cached(f"info:{full_id}", TTL_INFO, lambda: _info(full_id))


def _info(full_id):
    bid = series_id(full_id)

    with ThreadPoolExecutor(max_workers=2) as ex:
        f_detail = ex.submit(fetch, f"{BASE}/series/{full_id}")
        f_chaps  = ex.submit(fetch, f"{BASE}/series/{bid}/full-chapter-list")
        detail_html = f_detail.result()
        ch_html     = f_chaps.result()

    title_m  = re.search(r"<title>([^|<]+)", detail_html)
    type_m   = re.search(r"Type: </strong>.*?<a[^>]+>([^<]+)</a>", detail_html, re.S)
    status_m = re.search(r"Status: </strong>.*?<a[^>]+>([^<]+)</a>", detail_html, re.S)
    year_m   = re.search(r"Released: </strong>.*?<span>([^<]+)</span>", detail_html, re.S)
    og_img   = re.search(r'og:image" content="([^"]+)"', detail_html)

    tags = []
    for block in re.findall(r'Tag\(s\): </strong>(.*?)(?:</li>|</ul>)', detail_html, re.S):
        for name in re.findall(r"<a[^>]+>([^<]+)</a>", block):
            t = clean_text(name).strip()
            if t and t not in tags:
                tags.append(t)

    alt_titles = []
    for block in re.findall(r'Associated Name\(s\): </strong>(.*?)(?:</li>|</ul>)', detail_html, re.S):
        for item in re.findall(r"<li[^>]*>([^<]+)</li>", block):
            a = clean_text(item).strip()
            if a and a not in alt_titles:
                alt_titles.append(a)

    authors = []
    for block in re.findall(r'(?:Author|Artist)(?:s|\(s\))?: </strong>(.*?)(?:</li>|</ul>)', detail_html, re.S):
        for name in re.findall(r"<a[^>]+>([^<]+)</a>", block):
            n = clean_text(name)
            if n and n not in authors:
                authors.append(n)

    description = ""
    for p in re.findall(r"<p[^>]*>([\s\S]{80,600}?)</p>", detail_html):
        c = clean_text(p)
        if c and "{" not in c and "function" not in c and "Login" not in c:
            description = c
            break

    anchors = re.findall(
        r'<a\s+' + HREF + r'/chapters/([^"]+)"[^>]*>([\s\S]*?)</a>',
        ch_html, re.S
    )
    chapters = []
    for cid, inner in anchors:
        spans      = re.findall(r"<span[^>]*>([\s\S]*?)</span>", inner)
        text_spans = [clean_text(s) for s in spans if clean_text(s) and "{" not in s and len(clean_text(s)) > 1]
        ch_label   = text_spans[0] if text_spans else ""
        ch_num     = re.sub(r"(?i)(?:chapter|episode)\s*", "", ch_label).strip()
        dt_m       = re.search(r'datetime="([^"]+)"', inner)
        chapters.append({
            "id":        cid,
            "title":     ch_label,
            "chapter":   ch_num,
            "publishAt": dt_m.group(1) if dt_m else "",
        })
    chapters.reverse()

    raw_cover = og_img.group(1) if og_img else f"{COVER_BASE}/{bid}.jpg"
    return {
        "id":          full_id,
        "title":       clean_text(title_m.group(1)) if title_m else "",
        "description": description,
        "type":        clean_text(type_m.group(1)) if type_m else "",
        "status":      clean_text(status_m.group(1)) if status_m else "",
        "year":        clean_text(year_m.group(1)) if year_m else "",
        "tags":        tags,
        "altTitles":   alt_titles[:5],
        "image":       proxy_url(raw_cover),
        "authors":     authors,
        "chapters":    chapters,
    }


# ── Latest Updates ─────────────────────────────────────────────────────────

def latest_updates(page=1):
    return _cached(f"latest:{page}", TTL_LATEST, lambda: _latest_updates(page))


def _latest_updates(page):
    html     = fetch(f"{BASE}/latest-updates/{page}")
    articles = re.findall(r"<article([^>]*)>([\s\S]*?)</article>", html, re.S)
    results  = []

    for attrs, body in articles:
        title_m = re.search(r'data-tip="([^"]+)"', attrs)
        series  = re.search(HREF + r'/series/([A-Z0-9]+)/([^"]+)"', body)
        cover   = re.search(r'<img src="(https://temp\.compsci88\.com/[^"]+)"', body)
        ch_num  = re.search(r"(?:Chapter|Episode) ([0-9][^<]*)<", body)
        dt      = re.search(r'datetime="([^"]+)"', body)

        if not (series and title_m):
            continue

        sid = series.group(1)
        results.append({
            "id":        f"{sid}/{series.group(2)}",
            "title":     clean_text(title_m.group(1)),
            "image":     proxy_url(cover.group(1)) if cover else cover_url(sid),
            "status":    "",
            "type":      "",
            "chapter":   clean_text(ch_num.group(1)) if ch_num else "",
            "updatedAt": dt.group(1) if dt else "",
        })

    has_more = bool(re.search(
        rf'hx-get="(?:https://weebcentral\.com)?/latest-updates/{page + 1}"', html
    ))

    return {
        "results":  results,
        "hasMore":  has_more,
        "nextPage": page + 1,
    }


# ── Hot Updates ────────────────────────────────────────────────────────────

def hot_updates():
    return _cached("hot", TTL_HOT, _hot_updates)


def _hot_updates():
    html     = fetch(f"{BASE}/hot-updates")
    articles = re.findall(r"<article[^>]*>([\s\S]*?)</article>", html, re.S)
    results  = []
    seen     = set()

    for a in articles:
        series  = re.search(HREF + r'/series/([A-Z0-9]+)/([^"]+)"', a)
        chapter = re.search(HREF + r'/chapters/([A-Z0-9]+)"', a)
        cover   = re.search(r'<img src="(https://temp\.compsci88\.com/[^"]+)"', a)
        title   = re.search(r'alt="([^"]+) cover"', a)
        ch_num  = re.search(r"(?:Chapter|Episode) ([0-9][^<]*)</", a)
        dt      = re.search(r'datetime="([^"]+)"', a)

        if not (series and chapter and title):
            continue
        sid = series.group(1)
        if sid in seen:
            continue
        seen.add(sid)

        results.append({
            "id":        f"{sid}/{series.group(2)}",
            "title":     clean_text(title.group(1)),
            "image":     proxy_url(cover.group(1)) if cover else cover_url(sid),
            "status":    "",
            "type":      "",
            "chapter":   clean_text(ch_num.group(1)) if ch_num else "",
            "updatedAt": dt.group(1) if dt else "",
        })

    return results


# ── Random Pick ────────────────────────────────────────────────────────────

def random_series():
    pool = []
    seen = set()
    with _cache_lock:
        hot_entry = _cache.get("hot")
        latest_entry = _cache.get("latest:1")
    if hot_entry and hot_entry[0]:
        for item in hot_entry[0]:
            if item.get("id") and item["id"] not in seen:
                seen.add(item["id"])
                pool.append(item)
    if latest_entry and latest_entry[0]:
        for item in latest_entry[0].get("results", []):
            if item.get("id") and item["id"] not in seen:
                seen.add(item["id"])
                pool.append(item)
    if not pool:
        try:
            for item in hot_updates():
                if item.get("id") and item["id"] not in seen:
                    seen.add(item["id"])
                    pool.append(item)
        except Exception:
            pass
    if not pool:
        try:
            for item in latest_updates(1).get("results", []):
                if item.get("id") and item["id"] not in seen:
                    seen.add(item["id"])
                    pool.append(item)
        except Exception:
            pass
    if not pool:
        raise ValueError("No series available")
    return random.choice(pool)


# ── Pages ──────────────────────────────────────────────────────────────────

def pages(chapter_id):
    return _cached(f"pages:{chapter_id}", TTL_PAGES, lambda: _pages(chapter_id))


def _pages(chapter_id):
    url  = f"{BASE}/chapters/{chapter_id}/images?is_prev=False&current_page=1&reading_style=long_strip"
    html = fetch(url)

    imgs = re.findall(r'<img[^>]+class="[^"]*maw-w-full[^"]*"[^>]+src="([^"]+)"', html)
    if not imgs:
        imgs = re.findall(r'<img[^>]+src="(https://[^"]+\.(?:jpg|jpeg|png|webp)[^"]*?)"', html, re.I)
        imgs = [i for i in imgs if "weebcentral.com" not in i and "logo" not in i.lower()]

    return [{"page": i + 1, "img": proxy_url(img)} for i, img in enumerate(imgs)]


# ── Image byte cache ───────────────────────────────────────────────────────

_img_cache      = {}
_img_cache_lock = threading.Lock()
_img_cache_max  = 24
_img_sem        = threading.Semaphore(10)


def _img_get(url):
    with _img_cache_lock:
        return _img_cache.get(url)


def _img_put(url, body, ctype):
    with _img_cache_lock:
        if len(_img_cache) >= _img_cache_max:
            _img_cache.pop(next(iter(_img_cache)))
        _img_cache[url] = (body, ctype)


def _send_image(handler, body, ctype):
    handler.send_response(200)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Content-Length", str(len(body)))
    handler.send_header("Cache-Control", "public, max-age=86400")
    handler.send_header("X-Content-Type-Options", "nosniff")
    handler.end_headers()
    try:
        handler.wfile.write(body)
    except (BrokenPipeError, ConnectionResetError):
        pass


# ── Image proxy ─────────────────────────────────────────────────────────────

def _transcode(body, ctype, width):
    """Downscale to `width` px and re-encode as JPEG (needs Pillow; else passthrough)."""
    if not width:
        return body, ctype
    try:
        import io
        from PIL import Image
        im = Image.open(io.BytesIO(body))
        if im.width > width:
            im = im.resize((width, max(1, int(im.height * width / im.width))), Image.LANCZOS)
        if im.mode not in ("RGB", "L"):
            im = im.convert("RGB")
        out = io.BytesIO()
        im.save(out, "JPEG", quality=85)
        return out.getvalue(), "image/jpeg"
    except Exception:
        return body, ctype


def source_filters():
    return _cached("filters:weebcentral", 86400, _source_filters)


def _source_filters():
    page_html = fetch(f"{BASE}/search")
    raw_tags = re.findall(r'id="tag-([^"]+)"', page_html)
    tags = []
    seen = set()
    for t in raw_tags:
        if t.endswith("-value"):
            continue
        ct = clean_text(t)
        if ct and ct not in seen:
            seen.add(ct)
            tags.append(ct)

    def vals(name):
        return [
            clean_text(v)
            for v in re.findall(r'<input[^>]*value="([^"]+)"[^>]*name="' + name + r'"', page_html, re.S)
            if clean_text(v)
        ]

    return {
        "tags": tags,
        "types": vals("included_type"),
        "statuses": vals("included_status"),
        "sorts": vals("sort"),
        "official": vals("official"),
        "adult": vals("adult"),
    }


def _is_img_name(name):
    return os.path.splitext(name)[1].lower() in (".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif")


def local_library(root_dir):
    """Scan a local folder (and its Manga/ subdir) for .cbz archives and chapter folders."""
    base = os.path.abspath(os.path.expanduser(root_dir or "~/Downloads/Manga"))
    candidates = [base]
    manga_sub = os.path.join(base, "Manga")
    if os.path.isdir(manga_sub):
        candidates.insert(0, manga_sub)

    scan_root = next((c for c in candidates if os.path.isdir(c)), None)
    if not scan_root:
        return {"root": base, "series": []}

    series_map = {}
    for entry in sorted(os.listdir(scan_root)):
        full = os.path.join(scan_root, entry)
        if os.path.isfile(full) and entry.lower().endswith(".cbz"):
            sname = os.path.splitext(entry)[0]
            series_map.setdefault(sname, {"title": sname, "path": scan_root, "items": []})
            series_map[sname]["items"].append({
                "name": sname,
                "kind": "cbz",
                "path": full,
                "size": os.path.getsize(full),
            })
        elif os.path.isdir(full):
            items = []
            for sub in sorted(os.listdir(full)):
                sfull = os.path.join(full, sub)
                if os.path.isfile(sfull) and sub.lower().endswith(".cbz"):
                    items.append({
                        "name": os.path.splitext(sub)[0],
                        "kind": "cbz",
                        "path": sfull,
                        "size": os.path.getsize(sfull),
                    })
                elif os.path.isdir(sfull):
                    imgs = [f for f in os.listdir(sfull) if _is_img_name(f)]
                    if imgs:
                        items.append({
                            "name": sub,
                            "kind": "folder",
                            "path": sfull,
                            "pages": len(imgs),
                        })
            if not items:
                imgs = [f for f in os.listdir(full) if _is_img_name(f)]
                if imgs:
                    items.append({"name": entry, "kind": "folder", "path": full, "pages": len(imgs)})
            if items:
                series_map[entry] = {"title": entry, "path": full, "items": items}

    return {"root": scan_root, "series": list(series_map.values())}


def local_pages(target_path):
    """Return page list pointing at /local-image for a .cbz archive or image folder."""
    full = os.path.abspath(target_path)
    if os.path.isfile(full) and full.lower().endswith(".cbz"):
        with zipfile.ZipFile(full, "r") as zf:
            names = sorted(n for n in zf.namelist() if not n.endswith("/") and _is_img_name(n))
        return [
            {"img": f"http://127.0.0.1:{PORT}/local-image?path={quote(full, safe='')}&entry={quote(n, safe='')}", "raw": n}
            for n in names
        ]
    elif os.path.isdir(full):
        names = sorted(f for f in os.listdir(full) if os.path.isfile(os.path.join(full, f)) and _is_img_name(f))
        return [
            {"img": f"http://127.0.0.1:{PORT}/local-image?path={quote(full, safe='')}&entry={quote(n, safe='')}", "raw": n}
            for n in names
        ]
    raise ValueError("Path is not a readable .cbz archive or folder")


def serve_local_image(handler, target_path, entry):
    full = os.path.abspath(target_path)
    if not entry or ".." in entry.split("/") or entry.startswith("/"):
        raise ValueError("Invalid entry name")
    ext = os.path.splitext(entry)[1].lower()
    ctype = {
        ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
        ".webp": "image/webp", ".gif": "image/gif", ".avif": "image/avif",
    }.get(ext, "image/jpeg")

    if os.path.isfile(full) and full.lower().endswith(".cbz"):
        with zipfile.ZipFile(full, "r") as zf:
            body = zf.read(entry)
    elif os.path.isdir(full):
        fpath = os.path.abspath(os.path.join(full, entry))
        if not fpath.startswith(full + os.sep):
            raise ValueError("Path traversal blocked")
        with open(fpath, "rb") as f:
            body = f.read()
    else:
        raise ValueError("Local source not found")

    _send_image(handler, body, ctype)


def check_updates(series_ids):
    """Fetch latest chapter info for up to 24 saved series concurrently."""
    ids = [s.strip() for s in series_ids if s.strip()][:24]
    updates = {}

    def one(sid):
        try:
            d = info(sid)
            chs = d.get("chapters") or []
            latest = chs[-1] if chs else {}
            return sid, {
                "title": d.get("title", ""),
                "totalChapters": len(chs),
                "latestId": latest.get("id", ""),
                "latestNum": latest.get("chapter", ""),
                "publishAt": latest.get("publishAt", ""),
                "status": d.get("status", ""),
            }
        except Exception as e:
            return sid, {"error": str(e)}

    with ThreadPoolExecutor(max_workers=4) as ex:
        for sid, res in ex.map(one, ids):
            updates[sid] = res
    return {"updates": updates, "checkedAt": int(time.time())}


def anilist_sync(token, title, progress):
    """Sync chapter progress to AniList GraphQL API using a user-supplied OAuth token."""
    if not token or not title:
        raise ValueError("Missing AniList token or series title")
    import urllib.request
    endpoint = "https://graphql.anilist.co"

    def gql(query, variables):
        payload = json.dumps({"query": query, "variables": variables}).encode("utf-8")
        req = urllib.request.Request(
            endpoint, data=payload,
            headers={
                "Content-Type": "application/json",
                "Accept": "application/json",
                "Authorization": f"Bearer {token}",
                "User-Agent": "KomaMangaReader/3.0",
            },
        )
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read().decode("utf-8"))

    q_find = """
    query ($search: String) {
      Media(search: $search, type: MANGA) {
        id
        title { romaji english }
      }
    }
    """
    found = gql(q_find, {"search": title})
    media = ((found.get("data") or {}).get("Media"))
    if not media or not media.get("id"):
        raise ValueError(f"Could not match '{title}' on AniList")

    m_save = """
    mutation ($mediaId: Int, $progress: Int) {
      SaveMediaListEntry(mediaId: $mediaId, progress: $progress) {
        id
        progress
        status
      }
    }
    """
    saved = gql(m_save, {"mediaId": int(media["id"]), "progress": int(progress)})
    entry = ((saved.get("data") or {}).get("SaveMediaListEntry")) or {}
    return {
        "ok": True,
        "mediaId": media["id"],
        "matchedTitle": (media.get("title") or {}).get("english") or (media.get("title") or {}).get("romaji") or title,
        "progress": entry.get("progress", progress),
        "status": entry.get("status", ""),
    }


def _safe_filename(name):
    cleaned = re.sub(r'[/\\:*?"<>|\x00-\x1f]', "_", str(name or "")).strip()
    if not cleaned or re.fullmatch(r"\.+", cleaned):
        return "untitled"
    return cleaned


def _fetch_page_bytes(item):
    idx, page = item
    raw_url = page.get("raw", "") or ""
    if not raw_url:
        parsed = urlparse(page.get("img", ""))
        raw_url = (parse_qs(parsed.query).get("url") or [""])[0]
    _check_image_url(raw_url)
    body, ctype = _raw_get(raw_url, timeout=30)
    ext = "jpg"
    ct = (ctype or "").lower()
    if "png" in ct:
        ext = "png"
    elif "webp" in ct:
        ext = "webp"
    elif "gif" in ct:
        ext = "gif"
    elif "avif" in ct:
        ext = "avif"
    return idx, body, ext


def download_chapter(chapter_id, series_title, ch_label, out_root, fmt="cbz"):
    plist = pages(chapter_id)
    if not plist:
        raise ValueError("No pages found for chapter")
    base_dir = os.path.join(os.path.abspath(out_root), "Manga", _safe_filename(series_title))
    os.makedirs(base_dir, exist_ok=True)
    safe_ch = _safe_filename(ch_label)

    with ThreadPoolExecutor(max_workers=4) as ex:
        results = list(ex.map(_fetch_page_bytes, enumerate(plist, 1)))
    results.sort(key=lambda x: x[0])

    if fmt == "cbz":
        dest = os.path.join(base_dir, f"{safe_ch}.cbz")
        tmp = dest + ".part"
        with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_STORED) as zf:
            for idx, body, ext in results:
                zf.writestr(f"{idx:03d}.{ext}", body)
        os.replace(tmp, dest)
        return {"ok": True, "path": dest, "pages": len(results), "format": "cbz"}
    else:
        dest_dir = os.path.join(base_dir, safe_ch)
        os.makedirs(dest_dir, exist_ok=True)
        for idx, body, ext in results:
            fpath = os.path.join(dest_dir, f"{idx:03d}.{ext}")
            with open(fpath, "wb") as f:
                f.write(body)
        return {"ok": True, "path": dest_dir, "pages": len(results), "format": "folder"}


def proxy_image(handler, img_url, width=0):
    key = f"{img_url}|{width}"
    cached = _img_get(key)
    if cached:
        _send_image(handler, *cached)
        return

    with _img_sem:
        body, ctype = _raw_get(img_url)
        body, ctype = _transcode(body, ctype, width)

    _img_put(key, body, ctype)
    _send_image(handler, body, ctype)


# ── HTTP Server ────────────────────────────────────────────────────────────

class ThreadingHTTPServer(ThreadingMixIn, HTTPServer):
    daemon_threads      = True
    allow_reuse_address = True


_last_request = time.monotonic()
IDLE_SECONDS = int(os.environ.get("KOMA_IDLE_SECONDS", "900"))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        print(f"[manga-server] {fmt % args}")

    def _json(self, data, status=200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _error(self, msg, status=500):
        self._json({"error": msg}, status)

    def do_HEAD(self):
        parsed = urlparse(self.path)
        if parsed.path == "/image":
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def do_GET(self):
        global _last_request
        _last_request = time.monotonic()
        parsed = urlparse(self.path)
        qs     = parse_qs(parsed.query)

        def param(key, default=""):
            return (qs.get(key) or [default])[0]

        try:
            p = parsed.path

            if p == "/hot":
                self._json(hot_updates())
            elif p == "/latest":
                self._json(latest_updates(int(param("page", "1"))))
            elif p == "/random":
                self._json(random_series())
            elif p == "/filters":
                self._json(source_filters())
            elif p == "/search":
                q = param("q", "a") or "a"
                self._json(search(q, param("type") or None,
                                  int(param("offset", "0")),
                                  param("sort", "Latest Updates"),
                                  param("status") or None,
                                  param("tag") or None,
                                  param("excluded_tags") or None,
                                  param("adult", "Any") or "Any",
                                  param("official", "Any") or "Any"))
            elif p == "/local-library":
                self._json(local_library(param("dir") or "~/Downloads/Manga"))
            elif p == "/local-pages":
                tp = param("path")
                if not tp:
                    return self._error("missing path", 400)
                self._json(local_pages(tp))
            elif p == "/local-image":
                tp = param("path")
                ent = param("entry")
                if not tp or not ent:
                    return self._error("missing path or entry", 400)
                serve_local_image(self, tp, ent)
            elif p == "/check-updates":
                raw_ids = param("ids")
                if not raw_ids:
                    return self._json({"updates": {}, "checkedAt": int(time.time())})
                self._json(check_updates(raw_ids.split(",")))
            elif p == "/download-chapter":
                cid = param("chapterId")
                series_title = param("title", "Manga")
                ch_label = param("chapter", "Chapter")
                out_root = param("dir") or os.path.expanduser("~/Downloads")
                fmt = param("format", "cbz").lower()
                if not cid:
                    return self._error("missing chapterId", 400)
                self._json(download_chapter(cid, series_title, ch_label, out_root, fmt))
            elif p == "/info":
                mid = param("id")
                if not mid:
                    return self._error("missing id", 400)
                self._json(info(mid))
            elif p == "/pages":
                cid = param("chapterId")
                if not cid:
                    return self._error("missing chapterId", 400)
                self._json(pages(cid))
            elif p == "/image":
                img_url = param("url")  # parse_qs has already decoded it
                if not img_url:
                    return self._error("missing url", 400)
                proxy_image(self, img_url, int(param("w", "0") or 0))
            elif p == "/health":
                self._json({"ok": True})
            else:
                self._error("not found", 404)

        except (BrokenPipeError, ConnectionResetError):
            pass
        except BlockedURL as e:
            self._error(str(e), 403)
        except Exception as e:
            msg = str(e)
            low = msg.lower()
            if any(k in low for k in (
                "could not resolve host", "name or service not known",
                "temporary failure in name resolution", "nodename nor servname",
                "failed to resolve", "getaddrinfo failed", "network is unreachable",
                "no route to host", "curl: (6)", "curl: (7)",
            )):
                self._error(f"Internet is not connected ({msg})", 503)
            elif any(k in low for k in (
                "timed out", "timeout", "curl: (28)",
            )):
                self._error(f"Connection timed out ({msg})", 504)
            elif any(k in low for k in (
                "connection refused", "connection reset", "failed to connect",
                "ssl", "tls", "curl: (35)", "curl: (52)", "curl: (56)",
            )):
                self._error(f"Could not connect to WeebCentral ({msg})", 502)
            elif "429" in msg:
                self._error(f"Too many requests, wait a moment ({msg})", 429)
            elif "403" in msg:
                self._error(f"Source blocked the request ({msg})", 403)
            else:
                import traceback; traceback.print_exc()
                self._error(f"Source request failed ({msg})", 500)

    def do_POST(self):
        global _last_request
        _last_request = time.monotonic()
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length", "0") or 0)
            body = json.loads(self.rfile.read(min(length, 65536)).decode("utf-8") or "{}") if length > 0 else {}
            if parsed.path == "/anilist-sync":
                res = anilist_sync(body.get("token", ""), body.get("title", ""), int(body.get("progress", 0) or 0))
                self._json(res)
            else:
                self._error("not found", 404)
        except Exception as e:
            self._error(str(e), 400)


def exit_with_parent():
    """Quit once the shell that started us is gone: a killed Noctalia
    leaves its children running, and a stale server would hold the port."""
    parent = os.getppid()

    def watch():
        while os.getppid() == parent:
            time.sleep(2)
        os._exit(0)

    threading.Thread(target=watch, daemon=True).start()


def exit_when_idle():
    """Free the RAM when nobody has used the panel for a while; the plugin
    starts the server again on the next request."""
    def watch():
        while True:
            time.sleep(30)
            if time.monotonic() - _last_request > IDLE_SECONDS:
                os._exit(0)

    threading.Thread(target=watch, daemon=True).start()


def run():
    exit_with_parent()
    exit_when_idle()
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"[manga-server] Listening on http://127.0.0.1:{PORT} (threaded)")
    server.serve_forever()


if __name__ == "__main__":
    run()
