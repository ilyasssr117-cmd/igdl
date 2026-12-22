#!/usr/bin/env python3
"""igdl.py - anonymous public Instagram media downloader.

Single-file implementation. Uses Python standard-library modules only;
ffmpeg is optional and is used only to mux a higher-resolution DASH video.

Examples:
  python igdl.py https://www.instagram.com/reel/SHORTCODE/
  python igdl.py bulk username all
  python igdl.py bulk username pictures --limit 50
  python igdl.py bulk username videos
  python igdl.py --probe username

This tool only attempts media Instagram makes available to logged-out
visitors. It does not access private accounts, bypass login/age/region gates,
or evade server-enforced rate limits. Instagram's undocumented web endpoints
can change at any time; successful HTTP responses are not guaranteed to
contain media.
"""

from __future__ import annotations

import argparse
import copy
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import html as html_lib
import http.cookiejar
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)
CLIENT_HINTS = {
    "sec-ch-ua": '"Google Chrome";v="131", "Chromium";v="131", "Not_A Brand";v="24"',
    "sec-ch-ua-mobile": "?0",
    "sec-ch-ua-platform": '"Windows"',
}
IG_APP_ID = "936619743392459"
SHORTCODE_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
MAX_PAGE_BYTES = 8 * 1024 * 1024
MAX_MEDIA_BYTES = 1536 * 1024 * 1024
STATE_VERSION = 4
RESERVED_USERNAMES = {
    "p", "reel", "reels", "tv", "stories", "explore", "accounts",
    "share", "direct", "reels_tab", "about", "developer",
}
CDN_VOLATILE_QUERY_KEYS = {
    "oh", "oe", "_nc_ohc", "_nc_gid", "_nc_cat", "ccb", "_nc_sid",
    "_nc_zt", "edm", "ig_cache_key",
}


VERBOSE = False
PROBLEMS = []
_TTY = sys.stdout.isatty()
_COLOR = False  # colors off; set to True to turn them back on
if _COLOR and os.name == "nt":
    os.system("")  # turns on ANSI colors in the Windows console


E = '\033[1;31m'
G = '\033[1;35m'
Z = '\033[1;31m'
X = '\033[1;33m'
Z1 = '\033[2;31m'
F = '\033[2;32m'
A = '\033[2;34m'
C = '\033[2;35m'
B = '\x1b[38;5;208m'
Y = '\033[1;34m'
M = '\x1b[1;37m'
S = '\033[1;33m'
U = '\x1b[1;37m'

hit = 0  # files downloaded in this run


def color(text, code):
    return f"{code}{text}\033[0m" if _COLOR else str(text)


def log(*args, **kwargs):
    """Internal details: shown only with --verbose. Problems are remembered."""
    text = " ".join(str(a) for a in args).strip()
    if "processed (" not in text and "item(s) failed" not in text and text.startswith("!") or "processed (" not in text and "item(s) failed" not in text and any(w in text for w in (" closed", " failed", "did not return", "not returned", "stopped advancing", "did not advance", "cooling down")):
        PROBLEMS.append(text.lstrip("! "))
    if VERBOSE:
        print(*args, **kwargs)


def counts_line(posts, reels):
    return f"{color('Posts:', Y)} {posts}  {color('Reels:', G)} {reels}"


def short_reason(text):
    text = " ".join(str(text).split())
    return text if len(text) <= 160 else text[:157] + "..."


class IgdlError(Exception):
    """Expected downloader error suitable for display to the user."""


class RouteClosed(IgdlError):
    """A network route is rate-limited or requires a logged-in session."""

    def __init__(self, route: str, status: int, retry_after: float = 0.0):
        super().__init__(f"{route}: HTTP {status}")
        self.route = route
        self.status = status
        self.retry_after = max(0.0, float(retry_after))


@dataclass
class MediaItem:
    kind: str  # picture | video | video-page | thumbnail
    url: str
    media_id: str = ""
    shortcode: str = ""
    taken_at: int = 0
    width: int = 0
    height: int = 0
    dash_video: str = ""
    dash_audio: str = ""
    dash_width: int = 0


# ---------------------------------------------------------------------------
# Validation and safe filesystem paths
# ---------------------------------------------------------------------------

def _host_is(host: str, domain: str) -> bool:
    host = (host or "").lower().rstrip(".")
    domain = domain.lower().rstrip(".")
    return host == domain or host.endswith("." + domain)


def _validate_network_url(url: str, cdn_only: bool = False) -> urllib.parse.SplitResult:
    try:
        parsed = urllib.parse.urlsplit(str(url))
        host = parsed.hostname or ""
        port = parsed.port
    except (TypeError, ValueError) as exc:
        raise IgdlError(f"Invalid URL: {url!r}") from exc
    if parsed.scheme.lower() != "https":
        raise IgdlError("Only HTTPS network URLs are allowed.")
    if parsed.username is not None or parsed.password is not None:
        raise IgdlError("Credentials embedded in URLs are not allowed.")
    if port not in (None, 443):
        raise IgdlError("Non-standard URL ports are not allowed.")
    if cdn_only:
        allowed = _host_is(host, "cdninstagram.com") or _host_is(host, "fbcdn.net")
    else:
        allowed = (
            _host_is(host, "instagram.com")
            or _host_is(host, "cdninstagram.com")
            or _host_is(host, "fbcdn.net")
            or _host_is(host, "savefrom.net")
            or _host_is(host, "interapi.dev")
            or _host_is(host, "indown.net")
            or _host_is(host, "snapsave.app")
            or _host_is(host, "snapinsta.app")
        )
    if not allowed:
        raise IgdlError(f"Refusing URL outside allowed Instagram hosts: {host or '(no host)'}")
    return parsed


def _valid_username(value: str) -> bool:
    return (
        isinstance(value, str)
        and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._]{0,29}", value) is not None
        and ".." not in value
        and not value.endswith(".")
        and value.lower() not in RESERVED_USERNAMES
    )


def valid_shortcode(value: Any) -> bool:
    return isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9_-]{3,32}", value) is not None


def safe_filename(value: Any, fallback: str = "media") -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_-]+", "_", str(value or ""))
    cleaned = cleaned.strip("._-")[:80]
    return cleaned or fallback


def _looks_like_url(text: str) -> bool:
    value = (text or "").strip()
    return bool(
        "://" in value
        or value.lower().startswith("www.")
        or re.match(r"^[A-Za-z0-9.-]+\.[A-Za-z]{2,}(?::\d+)?/", value)
    )


def _parse_instagram_url(text: str):
    raw = (text or "").strip()
    if not _looks_like_url(raw):
        return None
    candidate = raw if "://" in raw else "https://" + raw
    try:
        parsed = urllib.parse.urlsplit(candidate)
        port = parsed.port
    except ValueError:
        return None
    host = parsed.hostname or ""
    if parsed.scheme.lower() not in ("http", "https"):
        return None
    if parsed.username is not None or parsed.password is not None:
        return None
    if port not in (None, 80, 443) or not _host_is(host, "instagram.com"):
        return None
    return parsed


def parse_shortcode(text: str) -> str:
    raw = (text or "").strip()
    parsed = _parse_instagram_url(raw)
    if _looks_like_url(raw) and parsed is None:
        return ""
    path = parsed.path if parsed is not None else raw
    parts = [part for part in path.split("/") if part]
    if parts and parts[0].lower() == "share":
        parts = parts[1:]
    for index, part in enumerate(parts):
        if part.lower() not in {"p", "reel", "reels", "tv"} or index + 1 >= len(parts):
            continue
        prefix = parts[:index]
        if prefix and not (len(prefix) == 1 and _valid_username(prefix[0])):
            continue
        code = parts[index + 1]
        return code if valid_shortcode(code) else ""
    return ""


def parse_username(text: str) -> str:
    raw = (text or "").strip()
    if raw.startswith("@"):
        raw = raw[1:]
    parsed = _parse_instagram_url(raw)
    if _looks_like_url(raw):
        if parsed is None:
            return ""
        parts = [part for part in parsed.path.split("/") if part]
        candidate = parts[0] if parts else ""
    elif "/" in raw or "\\" in raw:
        return ""
    else:
        candidate = raw
    return candidate if _valid_username(candidate) else ""


def _is_reel_url(text: str) -> bool:
    raw = (text or "").strip()
    parsed = _parse_instagram_url(raw)
    path = parsed.path if parsed is not None else raw
    parts = [part.lower() for part in path.split("/") if part]
    if parts and parts[0] == "share":
        parts = parts[1:]
    for index, part in enumerate(parts):
        if part in {"reel", "reels", "tv"} and index + 1 < len(parts):
            prefix = parts[:index]
            return not prefix or (len(prefix) == 1 and _valid_username(prefix[0]))
    return False


def _inside(root: Path, candidate: Path) -> Path:
    root_resolved = root.expanduser().resolve()
    candidate_resolved = candidate.expanduser().resolve()
    try:
        candidate_resolved.relative_to(root_resolved)
    except ValueError as exc:
        raise IgdlError(f"Refusing path outside output directory: {candidate_resolved}") from exc
    return candidate_resolved


def _profile_dir(out_dir: Path, username: str) -> Path:
    if not _valid_username(username):
        raise IgdlError("Invalid Instagram username.")
    root = Path(out_dir).expanduser().resolve()
    return _inside(root, root / username)


# ---------------------------------------------------------------------------
# Adaptive network router
# ---------------------------------------------------------------------------
@dataclass
class Router:
    delay: float = 2.0
    timeout: float = 15.0
    floor: float = 0.7
    cap: float = 90.0
    stats: dict = field(default_factory=dict)
    jar: http.cookiejar.CookieJar = field(default_factory=http.cookiejar.CookieJar)
    last_url: str = ""
    _last_request: float = 0.0
    _opener: Any = field(default=None, init=False, repr=False)

    def __post_init__(self):
        self.delay = min(self.cap, max(0.0, float(self.delay)))
        self._opener = urllib.request.build_opener(
            _InstagramRedirectHandler(),
            urllib.request.HTTPCookieProcessor(self.jar),
        )

    @property
    def cookies(self) -> dict:
        request = urllib.request.Request("https://www.instagram.com/")
        self.jar.add_cookie_header(request)
        raw = request.get_header("Cookie") or ""
        result = {}
        for pair in raw.split(";"):
            if "=" in pair:
                key, value = pair.strip().split("=", 1)
                result[key] = value
        return result

    def _stat(self, route: str) -> dict:
        stat = self.stats.setdefault(
            route, {"ok": 0, "fail": 0, "limited": 0, "cooldown": 0.0}
        )
        for key, default in (("ok", 0), ("fail", 0), ("limited", 0), ("cooldown", 0.0)):
            value = stat.get(key, default)
            if not isinstance(value, (int, float)) or value < 0:
                value = default
            stat[key] = value
        return stat

    def score(self, route: str) -> float:
        stat = self._stat(route)
        return stat["ok"] * 2 - stat["fail"] - stat["limited"] * 3

    def order(self, routes):
        now = time.time()
        ready = [route for route in routes if self._stat(route)["cooldown"] <= now]
        return sorted(ready, key=self.score, reverse=True)

    def cooldown_wait(self, routes) -> float:
        now = time.time()
        waits = [max(0.0, self._stat(route)["cooldown"] - now) for route in routes]
        positive = [wait for wait in waits if wait > 0]
        return min(positive) if positive else 0.0

    def _pace(self):
        wait = self.delay - (time.time() - self._last_request)
        if wait > 0:
            time.sleep(wait)

    def fetch(self, route, url, referer="https://www.instagram.com/", kind="api",
              data=None, extra_headers=None):
        _validate_network_url(url, cdn_only=False)
        stat = self._stat(route)
        remaining = stat["cooldown"] - time.time()
        if remaining > 0:
            raise RouteClosed(route, 429, remaining)
        self._pace()
        headers = self._headers(kind, referer)
        if extra_headers:
            headers.update(extra_headers)
        request = urllib.request.Request(url, data=data, headers=headers)
        try:
            with self._opener.open(request, timeout=self.timeout) as response:
                self._last_request = time.time()
                final_url = response.geturl()
                _validate_network_url(final_url, cdn_only=False)
                content = response.read(MAX_PAGE_BYTES + 1)
                if len(content) > MAX_PAGE_BYTES:
                    stat["fail"] += 1
                    raise IgdlError(f"{route}: response exceeded {MAX_PAGE_BYTES // (1024 * 1024)} MB cap")
                self.last_url = final_url
        except urllib.error.HTTPError as exc:
            self._last_request = time.time()
            if exc.code in (401, 403, 429):
                stat["limited"] += 1
                retry = _retry_after_seconds(exc.headers)
                cooldown = retry if retry > 0 else (600 if exc.code == 429 else 1800)
                stat["cooldown"] = time.time() + cooldown
                self.delay = min(self.cap, max(self.delay * 3, 10.0))
                raise RouteClosed(route, exc.code, cooldown) from exc
            stat["fail"] += 1
            try:
                body = exc.read(200).decode("utf-8", "ignore")
            except Exception:
                body = ""
            raise IgdlError(f"{route}: HTTP {exc.code} {body}".strip()) from exc
        except RouteClosed:
            raise
        except urllib.error.URLError as exc:
            self._last_request = time.time()
            stat["fail"] += 1
            raise IgdlError(f"{route}: network error {exc.reason}") from exc
        except (TimeoutError, OSError) as exc:
            self._last_request = time.time()
            stat["fail"] += 1
            raise IgdlError(f"{route}: network error {exc}") from exc
        if "/accounts/login" in self.last_url and route != "handshake":
            stat["limited"] += 1
            stat["cooldown"] = time.time() + 600
            self.delay = min(self.cap, max(self.delay * 3, 10.0))
            raise RouteClosed(route, 401, 600)
        return content

    @staticmethod
    def _headers(kind, referer):
        if kind == "page":
            return {
                "User-Agent": USER_AGENT,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
                "Accept-Language": "en-US,en;q=0.9",
                "Upgrade-Insecure-Requests": "1",
                "Sec-Fetch-Dest": "document",
                "Sec-Fetch-Mode": "navigate",
                "Sec-Fetch-Site": "none",
                "Sec-Fetch-User": "?1",
                **CLIENT_HINTS,
            }
        return {
            "User-Agent": USER_AGENT,
            "Accept": "*/*",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": referer,
            "X-IG-App-ID": IG_APP_ID,
            "X-ASBD-ID": "359341",
            "X-Requested-With": "XMLHttpRequest",
            "Sec-Fetch-Dest": "empty",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Site": "same-origin",
            **CLIENT_HINTS,
        }

    def mark(self, route: str, success: bool, pace: bool = True):
        stat = self._stat(route)
        stat["ok" if success else "fail"] += 1
        if not pace:
            return
        if success:
            self.delay = max(self.floor, self.delay * 0.92)
        else:
            self.delay = min(self.cap, max(self.floor, self.delay * 1.5))

    def summary(self) -> str:
        lines = []
        for route, stat in sorted(self.stats.items()):
            s = self._stat(route)
            lines.append(
                f"  {route:<22} ok={s['ok']} fail={s['fail']} "
                f"limited={s['limited']} score={self.score(route)}"
            )
        return "\n".join(lines)


class _InstagramRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _validate_network_url(newurl, cdn_only=False)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _retry_after_seconds(headers) -> float:
    if not headers:
        return 0.0
    value = headers.get("Retry-After")
    if not value:
        return 0.0
    try:
        return max(0.0, min(float(value), 86400.0))
    except (TypeError, ValueError):
        return 0.0


# ---------------------------------------------------------------------------
# Media downloader and safe resumable CDN transfer
# ---------------------------------------------------------------------------
@dataclass
class Downloader:
    out_dir: Path
    router: Router = field(default_factory=Router)
    debug: dict = field(default_factory=dict)
    lsd: str = ""
    harvested: dict = field(default_factory=dict)
    bundle_queries: dict = field(default_factory=dict)
    gated: bool = False
    rescan: bool = False
    profile_html: str = ""
    reels_status: str = "not reached"
    handshake_done: bool = False
    profile_page_id: str = ""
    profile_user_data: dict = field(default_factory=dict)
    expected_items: int = 0

    def _fetch_to(self, url: str, part: Path, _retried: bool = False):
        parsed = _validate_network_url(url, cdn_only=True)
        part = Path(part)
        part.parent.mkdir(parents=True, exist_ok=True)
        volatile = CDN_VOLATILE_QUERY_KEYS
        stable_query = sorted(
            (key, value)
            for key, value in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
            if key.lower() not in volatile
        )
        identity = hashlib.sha256(
            (parsed.hostname.lower() + parsed.path + "?" + urllib.parse.urlencode(stable_query)).encode()
        ).hexdigest()
        meta = part.with_name(part.name + ".meta")
        metadata = {}
        if part.exists() and part.stat().st_size:
            try:
                metadata = json.loads(meta.read_text("utf-8"))
            except (OSError, ValueError, TypeError):
                metadata = {}
            # Safe resume requires the same stable resource and a validator.
            if metadata.get("identity") != identity or not (
                metadata.get("etag") or metadata.get("last_modified")
            ):
                part.unlink(missing_ok=True)
                meta.unlink(missing_ok=True)
                metadata = {}
        size = part.stat().st_size if part.exists() else 0
        headers = {"User-Agent": USER_AGENT, "Referer": "https://www.instagram.com/"}
        if size:
            headers["Range"] = f"bytes={size}-"
            validator = metadata.get("etag") or metadata.get("last_modified")
            headers["If-Range"] = validator
        request = urllib.request.Request(url, headers=headers)

        class _CdnRedirectHandler(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, req, fp, code, msg, response_headers, newurl):
                _validate_network_url(newurl, cdn_only=True)
                return super().redirect_request(req, fp, code, msg, response_headers, newurl)

        opener = urllib.request.build_opener(_CdnRedirectHandler())
        wait = min(self.router.delay, 0.3) - (time.time() - self.router._last_request)
        if wait > 0:
            time.sleep(wait)
        try:
            response_cm = opener.open(request, timeout=60)
        except urllib.error.HTTPError as exc:
            self.router._last_request = time.time()
            if exc.code in (401, 403, 429):
                stat = self.router._stat("cdn")
                stat["limited"] += 1
                retry = _retry_after_seconds(exc.headers)
                cooldown = retry if retry > 0 else (600 if exc.code == 429 else 1800)
                stat["cooldown"] = time.time() + cooldown
                self.router.delay = min(self.router.cap, max(self.router.delay * 3, 10.0))
            if exc.code == 416 and size and not _retried:
                part.unlink(missing_ok=True)
                meta.unlink(missing_ok=True)
                return self._fetch_to(url, part, _retried=True)
            raise
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            self.router._last_request = time.time()
            raise IgdlError(f"CDN network error: {exc}") from exc

        with response_cm as response:
            self.router._last_request = time.time()
            final_url = response.geturl()
            final = _validate_network_url(final_url, cdn_only=True)
            response_etag = response.headers.get("ETag") or ""
            response_modified = response.headers.get("Last-Modified") or ""
            append = bool(size and response.status == 206)
            if response.status == 206:
                content_range = response.headers.get("Content-Range", "")
                match = re.fullmatch(r"bytes\s+(\d+)-(\d+)/(\d+|\*)", content_range.strip())
                if not append or not match:
                    part.unlink(missing_ok=True)
                    meta.unlink(missing_ok=True)
                    raise IgdlError(f"Invalid partial response Content-Range: {content_range!r}")
                start, end = int(match.group(1)), int(match.group(2))
                if start != size or end < start:
                    part.unlink(missing_ok=True)
                    meta.unlink(missing_ok=True)
                    raise IgdlError(f"Unexpected Content-Range for resume at byte {size}: {content_range!r}")
                if metadata.get("etag") and response_etag and metadata["etag"] != response_etag:
                    part.unlink(missing_ok=True)
                    meta.unlink(missing_ok=True)
                    raise IgdlError("CDN ETag changed during resume; partial discarded.")
                if metadata.get("last_modified") and response_modified and metadata["last_modified"] != response_modified:
                    part.unlink(missing_ok=True)
                    meta.unlink(missing_ok=True)
                    raise IgdlError("CDN Last-Modified changed during resume; partial discarded.")
                range_length = end - start + 1
                total = None if match.group(3) == "*" else int(match.group(3))
            else:
                # If-Range may legitimately return 200 when the validator changed.
                append = False
                range_length = None
                total = None
                size = 0
            content_length = response.headers.get("Content-Length")
            try:
                expected = int(content_length) if content_length is not None else None
            except ValueError:
                expected = None
            max_size = MAX_MEDIA_BYTES
            if expected is not None and size + expected > max_size:
                raise IgdlError("Refusing download larger than 1.5 GB.")
            if total is not None and total > max_size:
                raise IgdlError("Refusing download larger than 1.5 GB.")
            current_meta = {
                "identity": identity,
                "etag": response_etag or metadata.get("etag", ""),
                "last_modified": response_modified or metadata.get("last_modified", ""),
                "final_url": final.geturl(),
            }
            meta_tmp = meta.with_name(meta.name + ".tmp")
            meta_tmp.write_text(json.dumps(current_meta), encoding="utf-8")
            meta_tmp.replace(meta)
            received = 0
            with open(part, "ab" if append else "wb") as handle:
                while True:
                    chunk = response.read(256 * 1024)
                    if not chunk:
                        break
                    received += len(chunk)
                    if size + received > max_size:
                        raise IgdlError("Download exceeded 1.5 GB cap; partial retained.")
                    handle.write(chunk)
            if expected is not None and received != expected:
                raise IgdlError(
                    f"Incomplete CDN response: received {received}/{expected} bytes; partial kept."
                )
            if range_length is not None and received != range_length:
                raise IgdlError(
                    f"Range body length mismatch: received {received}/{range_length} bytes; partial kept."
                )
            if total is not None and part.stat().st_size != total:
                if part.stat().st_size > total:
                    part.unlink(missing_ok=True)
                    meta.unlink(missing_ok=True)
                    raise IgdlError("Downloaded file exceeded server-declared total size.")
                raise IgdlError(
                    f"Incomplete file: {part.stat().st_size}/{total} bytes; partial kept."
                )

    def download(self, item: MediaItem, folder: Path, stem: str):
        if item.kind not in {"picture", "video"}:
            raise IgdlError(f"Unsupported media kind: {item.kind}")
        ext = ".mp4" if item.kind == "video" else ".jpg"
        stem = safe_filename(stem)
        root = Path(self.out_dir).expanduser().resolve()
        folder = _inside(root, Path(folder))
        folder.mkdir(parents=True, exist_ok=True)
        folder = _inside(root, folder)
        target = _inside(root, folder / f"{stem}{ext}")
        for existing in folder.glob(stem + ".*"):
            if existing.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp", ".mp4", ".mkv"}:
                try:
                    if existing.is_file() and existing.stat().st_size > 0 and looks_like_media(existing, item.kind):
                        log(f"  skip (already have it): {existing.name}")
                        return existing, True
                except OSError:
                    continue
        part = target.with_suffix(ext + ".part")
        muxed = False
        if (item.kind == "video" and item.dash_video and item.dash_width > item.width
                and shutil.which("ffmpeg")):
            try:
                vpart = target.with_suffix(".v.part")
                apart = target.with_suffix(".a.part")
                self._fetch_to(item.dash_video, vpart)
                inputs = ["-i", str(vpart)]
                if item.dash_audio:
                    self._fetch_to(item.dash_audio, apart)
                    inputs += ["-i", str(apart)]
                subprocess.run(
                    ["ffmpeg", "-y", "-v", "error", *inputs, "-c", "copy", "-f", "mp4", str(part)],
                    check=True, timeout=300,
                )
                muxed = True
                vpart.unlink(missing_ok=True)
                apart.unlink(missing_ok=True)
                vpart.with_name(vpart.name + ".meta").unlink(missing_ok=True)
                apart.with_name(apart.name + ".meta").unlink(missing_ok=True)
                log(f"  DASH {item.dash_width}px muxed (progressive was {item.width}px)")
            except Exception as exc:
                log(f"  DASH mux failed ({exc}); using progressive rendition")
                part.unlink(missing_ok=True)
        if not muxed:
            try:
                self._fetch_to(item.url, part)
            except (urllib.error.URLError, OSError, IgdlError) as exc:
                raise IgdlError(f"Download failed for {stem}: {exc} (partial may be kept for safe resume)") from exc
        if not part.exists() or part.stat().st_size == 0 or not looks_like_media(part, item.kind):
            part.unlink(missing_ok=True)
            part.with_name(part.name + ".meta").unlink(missing_ok=True)
            raise IgdlError(f"Downloaded file for {stem} is not valid media; discarded.")
        real_ext = sniff_extension(part, item.kind)
        final_target = _inside(root, folder / f"{stem}{real_ext}")
        if final_target.exists():
            # Never overwrite an existing file from a different item silently.
            suffix = hashlib.sha256(item.url.encode()).hexdigest()[:8]
            final_target = _inside(root, folder / f"{stem}_{suffix}{real_ext}")
        part.replace(final_target)
        part.with_name(part.name + ".meta").unlink(missing_ok=True)
        log(f"  saved: {final_target} ({final_target.stat().st_size / 1e6:.2f} MB)")
        return final_target, False


def sniff_extension(path: Path, kind: str) -> str:
    with open(path, "rb") as handle:
        head = handle.read(16)
    if head[:3] == b"\xff\xd8\xff":
        return ".jpg"
    if head[:8] == b"\x89PNG\r\n\x1a\n":
        return ".png"
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return ".webp"
    if head[:4] == b"\x1aE\xdf\xa3":
        return ".mkv"
    if b"ftyp" in head:
        return ".mp4"
    return ".mp4" if kind == "video" else ".jpg"


def looks_like_media(path: Path, kind: str) -> bool:
    try:
        with open(path, "rb") as handle:
            head = handle.read(16)
    except OSError:
        return False
    if kind == "picture":
        return (
            head[:3] == b"\xff\xd8\xff"
            or head[:8] == b"\x89PNG\r\n\x1a\n"
            or (head[:4] == b"RIFF" and head[8:12] == b"WEBP")
        )
    return b"ftyp" in head or head[:4] == b"\x1aE\xdf\xa3"


# ---------------------------------------------------------------------------
# Instagram response parsing
# ---------------------------------------------------------------------------
def shortcode_to_media_id(shortcode: str) -> int:
    if not valid_shortcode(shortcode):
        raise IgdlError("Invalid Instagram shortcode.")
    media_id = 0
    for char in shortcode:
        media_id = media_id * 64 + SHORTCODE_ALPHABET.index(char)
    return media_id


def _safe_int(value, default=0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError, OverflowError):
        return default


def _best(candidates, url_keys=("url", "src")) -> str:
    best_url, best_score = "", -1
    for candidate in candidates or []:
        if not isinstance(candidate, dict):
            continue
        url = next((candidate.get(key) for key in url_keys if candidate.get(key)), "")
        if not isinstance(url, str) or not url:
            continue
        width = _safe_int(candidate.get("config_width") or candidate.get("width"))
        height = _safe_int(candidate.get("config_height") or candidate.get("height"), 1)
        score = width * max(height, 1)
        if score > best_score:
            best_url, best_score = url, score
    return best_url


def parse_dash_manifest(manifest: str):
    best_video = best_audio = None
    for match in re.finditer(r"<Representation\b([^>]*)>(.*?)</Representation>", manifest or "", re.S):
        attrs, body = match.group(1), match.group(2)
        url_match = re.search(r"<BaseURL>(.*?)</BaseURL>", body, re.S)
        if not url_match:
            continue
        url = html_lib.unescape(url_match.group(1).strip())
        width_match = re.search(r'\bwidth="(\d+)"', attrs)
        width = int(width_match.group(1)) if width_match else 0
        bandwidth_match = re.search(r'bandwidth="(\d+)"', attrs)
        bandwidth = int(bandwidth_match.group(1)) if bandwidth_match else 0
        is_audio = "audio" in attrs.lower() or width == 0
        candidate = (width, bandwidth, url)
        if is_audio:
            if best_audio is None or candidate > best_audio:
                best_audio = candidate
        elif best_video is None or candidate > best_video:
            best_video = candidate
    return best_video, best_audio


def collect_media(node, out: list[MediaItem], seen: set):
    if isinstance(node, list):
        for child in node:
            collect_media(child, out, seen)
        return
    if not isinstance(node, dict):
        return
    typename = node.get("__typename", "")
    media_type = node.get("media_type")
    shortcode = node.get("shortcode") or node.get("code") or ""
    taken_at = _safe_int(node.get("taken_at_timestamp") or node.get("taken_at"))
    media_id = str(node.get("id") or node.get("pk") or shortcode or "")

    def add(kind, url, **extra):
        if not isinstance(url, str) or not url:
            return
        parsed = urllib.parse.urlsplit(url)
        key = (kind, parsed.hostname or "", parsed.path, parsed.query)
        if key not in seen:
            seen.add(key)
            out.append(MediaItem(kind, url, media_id, shortcode, taken_at, **extra))

    if typename == "GraphSidecar" or media_type == 8:
        children = (node.get("edge_sidecar_to_children") or {}).get("edges") or node.get("carousel_media") or []
        for child in children:
            collect_media(child.get("node", child) if isinstance(child, dict) else child, out, seen)
        return

    if typename == "GraphVideo" or media_type == 2 or node.get("is_video") or node.get("_reel") or node.get("product_type") in ("clips", "igtv"):
        versions = node.get("video_versions") or []
        best = max(
            (v for v in versions if isinstance(v, dict)),
            key=lambda v: _safe_int(v.get("width")) * _safe_int(v.get("height")),
            default={},
        )
        video_url = node.get("video_url") or best.get("url") or ""
        dash_video, dash_audio = parse_dash_manifest(node.get("video_dash_manifest") or "")
        if video_url:
            add(
                "video", video_url,
                width=_safe_int(best.get("width")),
                height=_safe_int(best.get("height")),
                dash_video=dash_video[2] if dash_video else "",
                dash_audio=dash_audio[2] if dash_audio else "",
                dash_width=dash_video[0] if dash_video else 0,
            )
        elif valid_shortcode(shortcode):
            add("video-page", shortcode)
        return

    if typename == "GraphImage" or media_type == 1 or node.get("display_url") or node.get("image_versions2") or node.get("display_uri"):
        image_url = (
            _best(node.get("display_resources"))
            or _best((node.get("image_versions2") or {}).get("candidates"))
            or node.get("display_url")
            or node.get("display_uri")
            or ""
        )
        if image_url:
            add("picture", image_url)
            return

    for value in node.values():
        if isinstance(value, (dict, list)):
            collect_media(value, out, seen)


def _embedded_query_data(obj):
    """Yield Relay data embedded in __bbox.result.data blocks."""
    if isinstance(obj, dict):
        bbox = obj.get("__bbox")
        result = bbox.get("result") if isinstance(bbox, dict) else None
        if isinstance(result, dict) and isinstance(result.get("data"), dict):
            yield result["data"]
        for value in obj.values():
            yield from _embedded_query_data(value)
    elif isinstance(obj, list):
        for value in obj:
            yield from _embedded_query_data(value)


def _profile_user_from_blobs(blobs, username):
    """Merge xig_user_by_username blocks for the requested profile."""
    merged, target = {}, (username or "").lower()
    for blob in blobs:
        for data in list(_embedded_query_data(blob)) or [blob]:
            if not isinstance(data, dict):
                continue
            candidate = data.get("xig_user_by_username")
            if not isinstance(candidate, dict):
                continue
            name = str(candidate.get("username") or "").lower()
            if name and name != target:
                continue
            if candidate.get("pk") or candidate.get("id"):
                merged.update(candidate)
    return merged


def _named_connection(tree, key):
    if isinstance(tree, dict):
        value = tree.get(key)
        if isinstance(value, dict) and isinstance(value.get("edges"), list):
            return value
        for child in tree.values():
            found = _named_connection(child, key)
            if found:
                return found
    elif isinstance(tree, list):
        for child in tree:
            found = _named_connection(child, key)
            if found:
                return found
    return None


def extract_json_blobs(page_html: str):
    found = False
    # Script contents are raw text: unescaping entities before JSON
    # parsing can turn &quot; inside a string into a structural quote.
    for match in re.finditer(
        r'<script\b[^>]*(?:type=["\']application/json["\']|data-sjs)[^>]*>(.*?)</script>',
        page_html, re.I | re.S,
    ):
        try:
            yield json.loads(match.group(1).strip())
            found = True
        except (ValueError, TypeError):
            continue
    for match in re.finditer(r"__additionalDataLoaded\([^,]+,\s*(\{.*?\})\);", page_html, re.S):
        try:
            yield json.loads(match.group(1))
            found = True
        except (ValueError, TypeError):
            continue
    if found:
        return
    cleaned = page_html.replace("\\u0026", "&").replace("\\/", "/")
    if "video_url" in cleaned:
        for url in re.findall(r'https://[^"\'\\ ]+?\.mp4[^"\'\\ ]*', cleaned):
            yield {"__typename": "GraphVideo", "video_url": html_lib.unescape(url)}
    if "display_url" in cleaned:
        for url in re.findall(r'"display_url"\s*:\s*"(https://[^"]+)"', cleaned):
            yield {"__typename": "GraphImage", "display_url": html_lib.unescape(url)}


def parse_lsd(page: str) -> str:
    patterns = (
        r'"LSD"\s*,\s*\[\]\s*,\s*\{"token"\s*:\s*"([^"]+)"',
        r'"__eqmc"\s*:\s*\{"f"\s*:\s*"[^"]*"\s*,\s*"l"\s*:\s*"([^"]+)"',
        r'name="lsd"\s+value="([^"]+)"',
        r'"lsd"\s*:\s*"([A-Za-z0-9_-]{8,})"',
    )
    for pattern in patterns:
        match = re.search(pattern, page)
        if match:
            return match.group(1)
    return ""


def harvest_preloaders(dl: Downloader, page: str):
    decoder = json.JSONDecoder()
    for match in re.finditer(r'"queryID"\s*:\s*"(\d+)"\s*,\s*"variables"\s*:\s*', page):
        try:
            variables, end = decoder.raw_decode(page, match.end())
        except ValueError:
            continue
        name_match = re.search(r'"queryName"\s*:\s*"([^"]+)"', page[end:end + 2000])
        if name_match and isinstance(variables, dict):
            dl.harvested[name_match.group(1)] = (match.group(1), variables)
    if not dl.lsd:
        dl.lsd = parse_lsd(page)
    return dl.harvested


def harvest_bundles(dl: Downloader, page: str, wanted=()):
    urls = re.findall(r'https://static\.cdninstagram\.com/rsrc\.php/[^"\']+?\.js[^"\']*', page)
    for url in urls[:16]:
        if wanted and all(name in dl.bundle_queries for name in wanted):
            break
        try:
            bundle = dl.router.fetch("bundle", url, kind="page").decode("utf-8", "ignore")
        except (RouteClosed, IgdlError):
            continue
        for name, doc_id in re.findall(
            r'__d\("([A-Za-z0-9_]+)_instagramRelayOperation".{0,500}?exports\s*=\s*"(\d+)"',
            bundle,
        ):
            dl.bundle_queries.setdefault(name, doc_id)
    dl.debug["bundle"] = f"{len(dl.bundle_queries)} query ids harvested"
    return dl.bundle_queries


def ensure_session(dl: Downloader):
    # One handshake per run: if Instagram withholds the csrftoken
    # cookie, re-fetching the homepage before every GraphQL call
    # only burns the anonymous budget.
    if dl.handshake_done or (dl.lsd and dl.router.cookies.get("csrftoken")):
        return
    dl.handshake_done = True
    try:
        page = dl.router.fetch("handshake", "https://www.instagram.com/", kind="page").decode("utf-8", "ignore")
        harvest_preloaders(dl, page)
    except (RouteClosed, IgdlError):
        pass
    dl.router.mark("handshake", bool(dl.lsd or dl.router.cookies.get("csrftoken")))
    dl.debug["handshake"] = (
        f"lsd={'yes' if dl.lsd else 'no'} "
        f"csrftoken={'yes' if dl.router.cookies.get('csrftoken') else 'no'} "
        f"cookies={sorted(dl.router.cookies)}"
    )


def graphql_post(dl: Downloader, route: str, endpoint: str, doc_id: str,
                 friendly_name: str, variables: dict,
                 referer="https://www.instagram.com/") -> dict:
    ensure_session(dl)
    form = {
        "av": "0", "__user": "0", "__a": "1", "__req": "1", "dpr": "1",
        "lsd": dl.lsd or "a",
        "jazoest": "2" + str(sum(ord(char) for char in (dl.lsd or "a"))),
        "fb_api_caller_class": "RelayModern",
        "fb_api_req_friendly_name": friendly_name,
        "variables": json.dumps(variables, separators=(",", ":")),
        "server_timestamps": "true",
        "doc_id": str(doc_id),
    }
    headers = {"Content-Type": "application/x-www-form-urlencoded", "X-FB-LSD": dl.lsd or "a"}
    csrf = dl.router.cookies.get("csrftoken")
    if csrf:
        headers["X-CSRFToken"] = csrf
    raw = dl.router.fetch(
        route, f"https://www.instagram.com{endpoint}", referer=referer,
        kind="api", data=urllib.parse.urlencode(form).encode(), extra_headers=headers,
    ).decode("utf-8", "ignore")
    if raw.lstrip().startswith("<"):
        dl.debug[route] = f"HTML response ({len(raw)} bytes), not GraphQL JSON"
        return {}
    if raw.startswith("for (;;);"):
        raw = raw[len("for (;;);"):]
    try:
        data = json.loads(raw)
    except ValueError:
        dl.debug[route] = f"non-JSON response ({len(raw)} bytes): {raw[:120]!r}"
        return {}
    if not isinstance(data, dict):
        return {}
    errors = data.get("errors") or []
    messages = [str(e.get("message", ""))[:160]
                for e in errors[:3] if isinstance(e, dict)]
    dl.debug[route] = f"doc_id={doc_id} keys={sorted(data)[:5]} errors={messages}"
    if errors and not data.get("data"):
        raise IgdlError(f"{route}: GraphQL errors: "
                        f"{'; '.join(messages) or 'unknown'}")
    return data


# ---------------------------------------------------------------------------
# Post/reel surfaces
# ---------------------------------------------------------------------------
def _raw_video_url(page: str) -> str:
    cleaned = page.replace("\\/", "/").replace("\\u0026", "&").replace("\\u003D", "=")
    match = re.search(r'"video_url"\s*:\s*"(https://[^"]+?\.mp4[^"]*)"', cleaned)
    if match:
        return html_lib.unescape(match.group(1))
    candidates = []
    for url in re.findall(r'https://[^\s"\'<>]+?\.mp4[^\s"\'<>]*', cleaned):
        host = urllib.parse.urlsplit(url).hostname or ""
        if _host_is(host, "fbcdn.net") or _host_is(host, "cdninstagram.com"):
            candidates.append(html_lib.unescape(url))
    if candidates:
        def score(url):
            match = re.search(r"[?&]stp=[^&]*?(\d{3,4})x(\d{3,4})", url)
            return int(match.group(1)) * int(match.group(2)) if match else len(url)
        return max(set(candidates), key=score)
    return ""


def _note_expected(dl, text):
    if dl is None:
        return
    for pattern in (r'"carousel_media_count"\s*:\s*(\d+)',
                    r'"edge_sidecar_to_children"\s*:\s*\{"count"\s*:\s*(\d+)'):
        match = re.search(pattern, text or "")
        if match:
            dl.expected_items = max(getattr(dl, "expected_items", 0) or 0,
                                    int(match.group(1)))


def _items_from_html(page: str, dl=None, route="", target_code=""):
    _note_expected(dl, page)
    items, seen = [], set()
    for blob in extract_json_blobs(page):
        collect_media(blob, items, seen)
    items = [item for item in items if item.kind in {"picture", "video"}]
    if target_code and any(item.shortcode for item in items):
        items = [item for item in items if not item.shortcode or item.shortcode == target_code]
    if dl is not None and route:
        dl.debug[route] = (
            f"page={len(page)}B video_url={'video_url' in page} "
            f"mp4={page.count('.mp4')} display_url={'display_url' in page} "
            f"imgver={page.count('image_versions2')} "
            f"carousel={page.count('carousel_media')} "
            f"fbcdn_jpg={page.count('.jpg')} "
            f"gated_null={'if_not_gated_logged_out\\":null' in page} "
            f"items={len(items)}"
        )
    if not any(item.kind == "video" for item in items):
        video_url = _raw_video_url(page)
        if video_url:
            if len(items) == 1 and items[0].kind == "picture":
                items = []
            items.append(MediaItem("video", video_url, shortcode=target_code))
    if not items:
        # Raw CDN mining: the payload structure changes often, but
        # carousel slides still appear as fbcdn .jpg URLs in the
        # page. Feed-photo paths only (t51.*-15), largest variant
        # per path, profile pictures excluded by the -15 marker.
        cleaned = page.replace("\\/", "/").replace("\\u0026", "&") \
            .replace("\\u003D", "=")
        best = {}
        for url in re.findall(
                r"https://[^\s\"<>]+?\.jpg(?:\?[^\s\"<>]*)?", cleaned):
            url = html_lib.unescape(url)
            host = urllib.parse.urlsplit(url).hostname or ""
            if not (_host_is(host, "fbcdn.net")
                    or _host_is(host, "cdninstagram.com")):
                continue
            path = urllib.parse.urlsplit(url).path
            if "-15/" not in path:
                continue
            size_match = re.search(r"stp=[^&]*?(\d{3,4})x(\d{3,4})", url)
            size = int(size_match.group(1)) * int(size_match.group(2)) \
                if size_match else 0
            if path not in best or size > best[path][0]:
                best[path] = (size, url)
        if 2 <= len(best) <= 20:
            for _, url in best.values():
                items.append(MediaItem("picture", url,
                                       shortcode=target_code))
    if not items:
        cleaned = page.replace("\\/", "/").replace("\\u0026", "&")
        match = re.search(r'"display_url"\s*:\s*"(https://[^"]+)"', cleaned)
        if match:
            items.append(MediaItem("picture", html_lib.unescape(match.group(1)), shortcode=target_code))
    return items


def post_surface_polaris_page(dl: Downloader, shortcode: str):
    items = []
    for path in (f"/p/{shortcode}/", f"/reel/{shortcode}/"):
        page = dl.router.fetch("polaris_page", "https://www.instagram.com" + path, kind="page").decode("utf-8", "ignore")
        harvest_preloaders(dl, page)
        items = _items_from_html(page, dl, "polaris_page", shortcode)
        if not items and "if_not_gated_logged_out" not in page and ("ruling" in page or "gated" in page):
            dl.gated = True
        dl.debug["polaris_page"] = (
            dl.debug.get("polaris_page", "")
            + f" path={path} final={dl.router.last_url} gated={dl.gated} "
            + f"xig_polaris_media={'xig_polaris_media' in page} "
            + f"preloaders={sorted(dl.harvested)}"
        )
        if items:
            break
        harvest_bundles(dl, page)
    return items


KNOWN_POST_QUERIES = [
    ("/api/graphql", "28309390568695038", "PolarisLoggedOutDesktopWWWPostRootContentQuery",
     lambda sc: {"media_id": str(shortcode_to_media_id(sc))}),
    ("/api/graphql", "27130156389949648", "PolarisLoggedOutDesktopWWWPostRootContentQuery",
     lambda sc: {"media_id": str(shortcode_to_media_id(sc))}),
    ("/graphql/query", "28210188581965596", "PolarisPostRootQuery",
     lambda sc: {
         "shortcode": sc,
         "__relay_internal__pv__PolarisMultiCaptionCarouselEnabledrelayprovider": False,
         "__relay_internal__pv__PolarisShortDramaEnabledrelayprovider": False,
         "__relay_internal__pv__PolarisAIGMMediaWebLabelEnabledrelayprovider": False,
     }),
]


def post_surface_graphql(dl: Downloader, shortcode: str):
    attempts = []
    for name, (doc_id, variables) in dl.harvested.items():
        if "PostRoot" in name:
            endpoint = "/api/graphql" if "LoggedOut" in name else "/graphql/query"
            attempts.append((endpoint, doc_id, name, variables))
    for name, doc_id in dl.bundle_queries.items():
        if "PostRoot" in name and name not in dl.harvested:
            logged_out = "LoggedOut" in name
            endpoint = "/api/graphql" if logged_out else "/graphql/query"
            variables = {"media_id": str(shortcode_to_media_id(shortcode))} if logged_out else {"shortcode": shortcode}
            attempts.append((endpoint, doc_id, name, variables))
    attempts.extend((endpoint, doc_id, name, build(shortcode)) for endpoint, doc_id, name, build in KNOWN_POST_QUERIES)
    notes = []
    seen_attempts = set()
    for endpoint, doc_id, name, variables in attempts:
        signature = (endpoint, doc_id, name, json.dumps(variables, sort_keys=True, default=str))
        if signature in seen_attempts:
            continue
        seen_attempts.add(signature)
        try:
            data = graphql_post(
                dl, "graphql", endpoint, doc_id, name, variables,
                referer=f"https://www.instagram.com/p/{shortcode}/",
            )
        except RouteClosed as exc:
            notes.append(f"{name}@{endpoint}: HTTP {exc.status}")
            if exc.status == 429:
                break
            continue
        items, seen = [], set()
        collect_media(data.get("data") or data, items, seen)
        items = [item for item in items if item.kind in {"picture", "video"}]
        notes.append(f"{name}@{endpoint}: {len(items)} item(s)")
        if items:
            dl.debug["graphql"] = "; ".join(notes)
            return items
    dl.debug["graphql"] = "; ".join(notes) or "no attempt made"
    return []


def post_surface_embed_captioned(dl, shortcode):
    page = dl.router.fetch(
        "embed_captioned", f"https://www.instagram.com/p/{shortcode}/embed/captioned/", kind="page"
    ).decode("utf-8", "ignore")
    return _items_from_html(page, dl, "embed_captioned", shortcode)


def post_surface_embed(dl, shortcode):
    page = dl.router.fetch("embed", f"https://www.instagram.com/p/{shortcode}/embed/", kind="page").decode("utf-8", "ignore")
    return _items_from_html(page, dl, "embed", shortcode)


def post_surface_page_json(dl, shortcode):
    page = dl.router.fetch("page_json", f"https://www.instagram.com/p/{shortcode}/", kind="page").decode("utf-8", "ignore")
    return _items_from_html(page, dl, "page_json", shortcode)


def post_surface_og_meta(dl, shortcode):
    page = dl.router.fetch("og_meta", f"https://www.instagram.com/reel/{shortcode}/", kind="page").decode("utf-8", "ignore")
    video = re.search(r'property="og:video(?::secure_url)?"\s+content="([^"]+)"', page)
    dl.debug["og_meta"] = f"page={len(page)}B og_video={bool(video)} og_image={'og:image' in page}"
    if video:
        return [MediaItem("video", html_lib.unescape(video.group(1)), shortcode=shortcode)]
    image = re.search(r'property="og:image"\s+content="([^"]+)"', page)
    if image:
        return [MediaItem("picture", html_lib.unescape(image.group(1)), shortcode=shortcode)]
    return []


def post_surface_media_api(dl, shortcode):
    media_id = shortcode_to_media_id(shortcode)
    raw = dl.router.fetch("media_api", f"https://i.instagram.com/api/v1/media/{media_id}/info/")
    data = json.loads(raw)
    items, seen = [], set()
    collect_media(data.get("items") or data, items, seen)
    items = [item for item in items if item.kind in {"picture", "video"}]
    dl.debug["media_api"] = f"status={data.get('status')} keys={sorted(data)[:6]} media={len(items)}"
    return items


def post_surface_oembed(dl, shortcode):
    url = "https://api.instagram.com/oembed/?url=" + urllib.parse.quote(
        f"https://www.instagram.com/p/{shortcode}/", safe=""
    )
    data = json.loads(dl.router.fetch("oembed", url))
    thumbnail = data.get("thumbnail_url")
    return [MediaItem("thumbnail", thumbnail, shortcode=shortcode)] if thumbnail else []


def post_surface_savefrom(dl, shortcode):
    """Third-party resolver fallback (SaveFrom public form).

    Only reached when Instagram's own surfaces fail or return an
    incomplete carousel. The form response links media through
    media.sf-converter.com/get?...&uri=<fbcdn url>; the uri value is
    the direct CDN file, which is what we keep.
    """
    post_url = f"https://www.instagram.com/p/{shortcode}/"
    form = urllib.parse.urlencode({
        "sf_url": post_url, "sf_submit": "", "new": "2", "lang": "en",
        "app": "", "country": "ma", "os": "Windows", "browser": "Edge",
        "channel": "downloader",
    }).encode()
    try:
        dl.router.fetch(
            "savefrom",
            "https://en1.savefrom.net/15xA/download-from-instagram",
            kind="page")
    except (RouteClosed, IgdlError):
        pass
    raw = dl.router.fetch(
        "savefrom", "https://en1.savefrom.net/savefrom.php",
        referer="https://en1.savefrom.net/15xA/download-from-instagram",
        kind="page", data=form,
        extra_headers={"Content-Type": "application/x-www-form-urlencoded",
                       "Origin": "https://en1.savefrom.net"})
    page = raw.decode("utf-8", "ignore")
    items, seen = [], set()

    def add(url):
        url = html_lib.unescape(url or "")
        if not url or url in seen:
            return
        host = urllib.parse.urlsplit(url).hostname or ""
        if not (_host_is(host, "fbcdn.net")
                or _host_is(host, "cdninstagram.com")):
            return
        path = urllib.parse.urlsplit(url).path.lower()
        kind = "video" if path.endswith((".mp4", ".mov")) else "picture"
        seen.add(url)
        items.append(MediaItem(kind, url, shortcode=shortcode))

    for match in re.finditer(r"media\.sf-converter\.com/get\?([^\"'<> ]+)", page):
        query = urllib.parse.parse_qs(html_lib.unescape(match.group(1)))
        for uri in query.get("uri") or []:
            add(uri)
    if not items:
        for match in re.finditer(
                r"https://[^\"'<> ]+\.(?:jpg|jpeg|png|webp|mp4)(?:\?[^\"'<> ]*)?",
                page):
            add(match.group(0))
    dl.debug["savefrom"] = f"page={len(page)}B media={len(items)}"
    return items


def post_surface_interapi(dl, shortcode):
    """Keyless resolver fallback (30 req/hour/IP without a key).

    Carousels return every slide in many sizes sharing one CDN
    path; keep the largest variant per path.
    """
    post_url = f"https://www.instagram.com/p/{shortcode}/"
    raw = dl.router.fetch(
        "interapi",
        "https://api.interapi.dev/api/v1/instagram?url="
        + urllib.parse.quote(post_url, safe=""),
        kind="api")
    data = json.loads(raw)
    media = data.get("media") or (data.get("data") or {}).get("media") or []
    best = {}
    for entry in media:
        if not isinstance(entry, dict):
            continue
        url = entry.get("url") or ""
        host = urllib.parse.urlsplit(url).hostname or ""
        if not (_host_is(host, "fbcdn.net")
                or _host_is(host, "cdninstagram.com")):
            continue
        path = urllib.parse.urlsplit(url).path
        quality = str(entry.get("quality") or "")
        size = 0
        match = re.match(r"(\d+)x(\d+)", quality)
        if match:
            size = int(match.group(1)) * int(match.group(2))
        kind = "video" if entry.get("type") == "video" \
            or path.lower().endswith((".mp4", ".mov")) else "picture"
        if path not in best or size > best[path][0]:
            best[path] = (size, MediaItem(kind, url, shortcode=shortcode))
    items = [item for _, item in best.values()]
    dl.debug["interapi"] = f"media={len(media)} unique={len(items)}"
    return items


def _jwt_media_url(token):
    """snapcdn download links carry a JWT whose payload names the
    direct CDN file; decode it instead of downloading via proxy."""
    try:
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        import base64
        decoded = base64.urlsafe_b64decode(payload).decode("utf-8", "ignore")
    except Exception:
        return ""
    match = re.search(r"https://[^\s\"'<>]+?\.(?:jpg|jpeg|png|webp|mp4|mov)(?:\?[^\s\"'<>]*)?", decoded)
    return match.group(0) if match else ""


def post_surface_indown(dl, shortcode):
    """Resolver fallback: indown.net ajaxSearch (no token needed)."""
    post_url = f"https://www.instagram.com/p/{shortcode}/"
    form = urllib.parse.urlencode({
        "q": post_url, "vt": "reel", "t": "media",
        "lang": "en", "v": "v2"}).encode()
    raw = dl.router.fetch(
        "indown", "https://indown.net/api/ajaxSearch", kind="api",
        referer="https://indown.net/", data=form,
        extra_headers={
            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": "https://indown.net"})
    data = json.loads(raw)
    page = data.get("data") or ""
    items, seen = [], set()
    for href in re.findall(r'href=["\'](https://[^"\']+)["\']', page):
        href = html_lib.unescape(href)
        url = href
        token = re.search(r"token=([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)", href)
        if token:
            url = _jwt_media_url(token.group(1)) or href
        host = urllib.parse.urlsplit(url).hostname or ""
        if not (_host_is(host, "fbcdn.net")
                or _host_is(host, "cdninstagram.com")):
            continue
        path = urllib.parse.urlsplit(url).path
        if path in seen:
            continue
        seen.add(path)
        kind = "video" if path.lower().endswith((".mp4", ".mov")) else "picture"
        items.append(MediaItem(kind, url, shortcode=shortcode))
    dl.debug["indown"] = (f"status={data.get('status')} "
                          f"page={len(page)}B media={len(items)}")
    return items


def _snapsave_decode(data):
    """Decode snapsave.app's obfuscated JS response to its HTML.

    The service returns JS wrapping an encoded payload:
    ...decodeURIComponent(escape(r))}("h","u","n","t","e","r"))
    Each delimiter-separated chunk of h, with characters of n mapped
    back to their indices, is a base-e number; minus t it is one
    character code of the real page.
    """
    try:
        args = data.split("decodeURIComponent(escape(r))}(")[1] \
            .split("))")[0].split(",")
        args = [value.replace('"', "").strip() for value in args]
        h, _u, n, t, e, _r = args[:6]
        t_num, e_num = int(t), int(e)
    except (IndexError, ValueError) as exc:
        raise IgdlError("snapsave: unrecognized response shape") from exc
    digits = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ+/"

    def convert(text, src_base, dst_base):
        src = digits[:src_base]
        value = 0
        for power, char in enumerate(reversed(text)):
            index = src.find(char)
            if index != -1:
                value += index * (src_base ** power)
        if value == 0:
            return "0"
        out = ""
        dst = digits[:dst_base]
        while value > 0:
            out = dst[value % dst_base] + out
            value //= dst_base
        return out

    delimiter = n[e_num]
    result = []
    for chunk in h.split(delimiter):
        if not chunk:
            continue
        for index, char in enumerate(n):
            chunk = chunk.replace(char, str(index))
        result.append(chr(int(convert(chunk, e_num, 10)) - t_num))
    decoded = "".join(result)
    try:
        decoded = bytes(ord(char) & 0xFF for char in decoded) \
            .decode("utf-8")
    except (UnicodeDecodeError, ValueError):
        pass
    alert = decoded.split(
        'document.querySelector("#alert").innerHTML = "')
    if len(alert) > 1 and alert[1].split('";')[0].strip():
        raise IgdlError("snapsave: " + alert[1].split('";')[0].strip())
    section = decoded.split(
        'getElementById("download-section").innerHTML = "')
    if len(section) < 2:
        raise IgdlError("snapsave: no download section in response")
    page = section[1].split(
        '"; document.getElementById("inputData").remove(); ')[0]
    return page.replace("\\", "")


def _unwrap_snapinsta(url):
    prefix = "https://snapinsta.app/photo.php?photo="
    if url.startswith(prefix):
        return urllib.parse.unquote(url[len(prefix):])
    return url


def post_surface_snapsave(dl, shortcode):
    """Resolver fallback: snapsave.app action.php (no token needed).

    Carousels come back as download-items blocks, one per slide;
    for a photo slide the thumbnail URL is the full CDN file
    (possibly wrapped in a snapinsta.app photo.php proxy), for a
    video slide the button href is.
    """
    post_url = f"https://www.instagram.com/p/{shortcode}/"
    form = urllib.parse.urlencode({"url": post_url}).encode()
    raw = dl.router.fetch(
        "snapsave", "https://snapsave.app/action.php?lang=en",
        kind="api", referer="https://snapsave.app/", data=form,
        extra_headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Origin": "https://snapsave.app"})
    page = _snapsave_decode(raw.decode("utf-8", "ignore"))
    items, seen = [], set()

    def add(url, kind=""):
        url = _unwrap_snapinsta(html_lib.unescape(url or ""))
        host = urllib.parse.urlsplit(url).hostname or ""
        if not (_host_is(host, "fbcdn.net")
                or _host_is(host, "cdninstagram.com")):
            return
        path = urllib.parse.urlsplit(url).path
        if path in seen:
            return
        seen.add(path)
        if not kind:
            kind = "video" if path.lower().endswith((".mp4", ".mov")) \
                else "picture"
        items.append(MediaItem(kind, url, shortcode=shortcode))

    starts = [match.start()
              for match in re.finditer(r"download-items(?![\w-])", page)]
    for position, start in enumerate(starts):
        end = starts[position + 1] if position + 1 < len(starts) \
            else len(page)
        block = page[start:end]
        thumb = re.search(r'<img[^>]+src=["\']([^"\']+)["\']', block)
        link = re.search(r'<a[^>]+href=["\']([^"\']+)["\']', block)
        if "Download Photo" in block or "Download photo" in block:
            add(thumb.group(1) if thumb else
                (link.group(1) if link else ""), "picture")
        elif link:
            add(link.group(1), "video")
        elif thumb:
            add(thumb.group(1), "picture")
    if not items:
        for url in re.findall(
                r"https://[^\"'<> ]+\.(?:jpg|jpeg|png|webp|mp4|mov)"
                r"(?:\?[^\"'<> ]*)?", page):
            add(url)
    dl.debug["snapsave"] = f"page={len(page)}B media={len(items)}"
    return items


POST_SURFACES = {
    "polaris_page": post_surface_polaris_page,
    "graphql": post_surface_graphql,
    "embed_captioned": post_surface_embed_captioned,
    "media_api": post_surface_media_api,
    "embed": post_surface_embed,
    "page_json": post_surface_page_json,
    "savefrom": post_surface_savefrom,
    "interapi": post_surface_interapi,
    "indown": post_surface_indown,
    "snapsave": post_surface_snapsave,
    # og:image is a cropped preview of slide 1 only. It is a last
    # resort, never proof a carousel is complete.
    "og_meta": post_surface_og_meta,
}


def fetch_post_media(dl, shortcode, probe=False, expect_video=False,
                     min_items=1):
    """Race the post surfaces in parallel instead of trying them one
    by one: sequential probing of 7 surfaces with pacing was the
    130-second hang. Authoritative surfaces (polaris/graphql/
    media_api/savefrom) end the race when complete; embed-style
    surfaces get a short grace period for an authoritative answer
    so a 1-picture embed cannot mask a carousel. og:image is only
    fetched when nothing else produced media."""
    if not valid_shortcode(shortcode):
        raise IgdlError("Invalid Instagram shortcode.")
    dl.expected_items = 0
    expected = max(1, min_items)
    routes = [r for r in dl.router.order(list(POST_SURFACES))
              if r != "og_meta"]
    authoritative = {"polaris_page", "graphql", "media_api", "savefrom",
                     "interapi", "indown", "snapsave"}
    merged, seen_keys, report = [], set(), []

    def run(route):
        clone = copy.copy(dl)
        clone.router = Router(delay=0, timeout=12)
        clone.router.stats = dl.router.stats
        clone.router.jar = dl.router.jar
        clone.debug = dl.debug
        clone.harvested = dl.harvested
        clone.bundle_queries = dl.bundle_queries
        clone.expected_items = 0
        items = POST_SURFACES[route](clone, shortcode)
        return items, clone

    def absorb(route, items, clone):
        nonlocal expected
        expected = max(expected, getattr(clone, "expected_items", 0) or 0)
        if getattr(clone, "gated", False):
            dl.gated = True
        if getattr(clone, "lsd", ""):
            dl.lsd = clone.lsd
            dl.handshake_done = True
        useful = any(i.kind == ("video" if expect_video else i.kind)
                     and i.kind in ("picture", "video") for i in items)
        if expect_video:
            useful = any(i.kind == "video" for i in items)
        dl.router.mark(route, useful, pace=False)
        report.append((route, "ok" if useful else "empty/poster-only",
                       len(items)))
        for item in items:
            if item.kind == "thumbnail":
                continue
            key = (item.kind, item.media_id or "",
                   urllib.parse.urlsplit(item.url).path)
            if key not in seen_keys:
                seen_keys.add(key)
                item.shortcode = item.shortcode or shortcode
                item._route = route
                merged.append(item)

    def usable():
        items = [i for i in merged if i.kind in ("picture", "video")]
        return [i for i in items if i.kind == "video"] \
            if expect_video else items

    if probe:
        for route in routes + ["og_meta"]:
            try:
                items, clone = run(route)
                absorb(route, items, clone)
            except RouteClosed as exc:
                report.append((route, f"closed HTTP {exc.status}", 0))
            except (IgdlError, ValueError, TypeError, KeyError) as exc:
                dl.router.mark(route, False)
                report.append((route, f"error: {exc}", 0))
        for route, status, count in report:
            print(f"  {route:<18} {status:<20} items={count}")
            if dl.debug.get(route):
                print(f"  {'':<18} {dl.debug[route]}")
        return usable()

    grace_deadline = None
    pool = ThreadPoolExecutor(max_workers=min(7, len(routes) or 1))
    try:
            futures = {pool.submit(run, route): route for route in routes}
            pending = set(futures)
            while pending:
                timeout = 16
                if grace_deadline:
                    timeout = max(0.1, grace_deadline - time.time())
                done = set()
                try:
                    for future in as_completed(pending, timeout=timeout):
                        done.add(future)
                        route = futures[future]
                        try:
                            items, clone = future.result()
                            absorb(route, items, clone)
                        except RouteClosed as exc:
                            report.append((route,
                                           f"closed HTTP {exc.status}", 0))
                        except (IgdlError, ValueError, TypeError,
                                KeyError) as exc:
                            dl.router.mark(route, False)
                            report.append((route, f"error: {exc}", 0))
                        if len(usable()) >= expected and usable():
                            if route in authoritative:
                                pending.clear()
                                break
                            if grace_deadline is None:
                                grace_deadline = time.time() + 3
                        pending.discard(future)
                        if grace_deadline and time.time() >= grace_deadline \
                                and len(usable()) >= expected:
                            pending.clear()
                            break
                except TimeoutError:
                    break
                pending -= done
                if grace_deadline and time.time() >= grace_deadline \
                        and len(usable()) >= expected:
                    break

    finally:
        pool.shutdown(wait=False, cancel_futures=True)
    auth = [i for i in usable()
            if getattr(i, "_route", "") in authoritative]
    if len(auth) >= expected and auth:
        return auth
    if not usable() and not expect_video:
        try:
            items, clone = run("og_meta")
            absorb("og_meta", items, clone)
        except (RouteClosed, IgdlError, ValueError, TypeError, KeyError):
            pass
    return usable()

def download_single(dl, url):
    shortcode = parse_shortcode(url)
    if not shortcode:
        raise IgdlError("That does not look like a valid Instagram post/reel URL.")
    expect_video = _is_reel_url(url)
    log(f"Post {shortcode}: checking public logged-out surfaces...")
    items = fetch_post_media(dl, shortcode, expect_video=expect_video)
    if not items and dl.gated:
        raise IgdlError(
            "Instagram returned a gated response instead of media. "
            "This script does not bypass login, age, region, or privacy restrictions."
        )
    if not items:
        kind = "video" if expect_video else "media"
        raise IgdlError(
            f"No {kind} extracted anonymously. The post may be private, deleted, "
            "restricted, or this IP may be temporarily limited. Run --probe for diagnostics."
        )
    folder = _inside(Path(dl.out_dir).resolve(), Path(dl.out_dir).resolve() / shortcode)
    saved = skipped = 0
    def one(pair):
        index, item = pair
        stem = f"{shortcode}_{index:02d}" if len(items) > 1 else shortcode
        return dl.download(item, folder, stem)[1]
    with ThreadPoolExecutor(max_workers=min(6, len(items))) as pool:
        for already in pool.map(one, enumerate(items, 1)):
            if already:
                skipped += 1
            else:
                saved += 1
    print(color(f"Saved: {saved}", F)
          + (f"  Already had: {skipped}" if skipped else "")
          + f"  in {folder}")
    if len(items) == 1 and getattr(items[0], "_route", "") == "og_meta":
        print(color("Warning: only the cropped og:image preview was "
                    "reachable; the full post may have more media.", S))
    log("Route scores:\n" + dl.router.summary())


# ---------------------------------------------------------------------------
# Profile parsing and pagination
# ---------------------------------------------------------------------------
def _find_timeline(node):
    if isinstance(node, dict):
        timeline = node.get("edge_owner_to_timeline_media")
        if isinstance(timeline, dict) and isinstance(timeline.get("edges"), list):
            return timeline
        for value in node.values():
            found = _find_timeline(value)
            if found:
                return found
    elif isinstance(node, list):
        for child in node:
            found = _find_timeline(child)
            if found:
                return found
    return None


def _find_user(node, username):
    if isinstance(node, dict):
        if node.get("username") == username and (node.get("id") or node.get("pk")):
            return node
        for value in node.values():
            found = _find_user(value, username)
            if found:
                return found
    elif isinstance(node, list):
        for child in node:
            found = _find_user(child, username)
            if found:
                return found
    return None


def _find_connection(node):
    candidates = []

    def walk(current):
        if isinstance(current, dict):
            edges = current.get("edges")
            if isinstance(edges, list) and edges:
                first = edges[0] if isinstance(edges[0], dict) else {}
                child = first.get("node") or {}
                child = child.get("media") or child if isinstance(child, dict) else {}
                if isinstance(child, dict) and (child.get("code") or child.get("shortcode")):
                    page_info = current.get("page_info") or {}
                    has_cursor = bool(page_info.get("end_cursor"))
                    candidates.append((1 if has_cursor else 0, len(edges), current))
            for value in current.values():
                walk(value)
        elif isinstance(current, list):
            for child in current:
                walk(child)

    walk(node)
    if not candidates:
        return None
    candidates.sort(key=lambda value: (value[0], value[1]), reverse=True)
    return candidates[0][2]


def _connection_richness(grid):
    if not isinstance(grid, dict):
        return -1
    edges = grid.get("edges") or []
    page_info = grid.get("page_info") or {}
    score = len(edges) * 10
    if page_info.get("has_next_page") and page_info.get("end_cursor"):
        score += 1000
    for edge in edges:
        node = (edge.get("node") or {}) if isinstance(edge, dict) else {}
        node = node.get("media") or node
        if isinstance(node, dict):
            if node.get("media_type") is not None:
                score += 2
            if any(node.get(key) for key in ("display_uri", "display_url", "image_versions2", "video_versions", "carousel_media")):
                score += 3
    return score


def profile_first_page(dl: Downloader, username: str):
    errors = []
    user_id = ""
    is_private = False
    candidates = []  # (timeline, source, source_rank)
    routes = dl.router.order(["profile_page", "web_profile_info"])
    for route in routes:
        try:
            if route == "web_profile_info":
                raw = dl.router.fetch(
                    route,
                    "https://www.instagram.com/api/v1/users/web_profile_info/?username="
                    + urllib.parse.quote(username),
                    kind="api",
                )
                data = json.loads(raw)
                user = ((data.get("data") or {}).get("user") or {}) if isinstance(data, dict) else {}
                if user:
                    user_id = user_id or str(user.get("id") or user.get("pk") or "")
                    is_private = bool(user.get("is_private"))
                    timeline = user.get("edge_owner_to_timeline_media") or {}
                    if timeline.get("edges"):
                        candidates.append((timeline, "graphql_page", 2))
                dl.debug[route] = f"user={'yes' if user else 'no'} edges={len((user.get('edge_owner_to_timeline_media') or {}).get('edges') or []) if user else 0}"
                dl.router.mark(route, bool(user))
            else:
                page = dl.router.fetch(route, f"https://www.instagram.com/{username}/", kind="page").decode("utf-8", "ignore")
                dl.profile_html = page
                harvest_preloaders(dl, page)
                found_user = None
                found_timeline = None
                found_source = ""
                blobs = list(extract_json_blobs(page))
                ssr_user = _profile_user_from_blobs(blobs, username)
                if ssr_user:
                    dl.profile_user_data = dict(ssr_user)
                    # Relay page id != numeric pk: posts connection
                    # uses the page id, reels use the pk.
                    dl.profile_page_id = str(ssr_user.get("id") or "")
                    found_user = ssr_user
                    ordered = ssr_user.get(
                        "polaris_ordered_timeline_connection") or {}
                    if isinstance(ordered, dict) and ordered.get("edges"):
                        found_timeline = ordered
                        found_source = "posts_tab"
                for blob in blobs:
                    found_user = found_user or _find_user(blob, username)
                    direct = _find_timeline(blob)
                    if direct and direct.get("edges"):
                        if not found_timeline or len(direct.get("edges") or []) > len(found_timeline.get("edges") or []):
                            found_timeline = direct
                            found_source = "graphql_page"
                    else:
                        connection = _find_connection(blob)
                        if connection and connection.get("edges") and (
                            not found_timeline or len(connection.get("edges") or []) > len(found_timeline.get("edges") or [])
                        ):
                            found_timeline = connection
                            found_source = "posts_tab" if any("ProfilePostsTab" in name for name in dl.harvested) else ""
                if found_user:
                    user_id = user_id or str(found_user.get("pk") or found_user.get("id") or "")
                    is_private = bool(found_user.get("is_private"))
                if found_timeline and found_timeline.get("edges"):
                    candidates.append((found_timeline, found_source, 1))
                dl.debug[route] = (
                    f"page={len(page)}B user={'yes' if found_user else 'no'} "
                    f"edges={len((found_timeline or {}).get('edges') or [])} "
                    f"preloaders={sorted(dl.harvested)}"
                )
                dl.router.mark(route, bool(found_user or (found_timeline or {}).get("edges")))
        except RouteClosed as exc:
            errors.append(f"{route}: HTTP {exc.status}")
            dl.debug[route] = str(exc)
        except (IgdlError, ValueError, TypeError) as exc:
            errors.append(f"{route}: {exc}")
            dl.debug[route] = str(exc)

    if candidates:
        candidates.sort(key=lambda value: (_connection_richness(value[0]), value[2]), reverse=True)
        timeline, timeline_source, _ = candidates[0]
    else:
        timeline, timeline_source = {}, ""

    # Generic profile-page connections do not always expose which query
    # produced them. Prefer the harvested posts-tab cursor when available;
    # otherwise use the owner-timeline GraphQL family when a user id exists.
    # If Instagram changes the cursor contract, the saved-cursor recovery
    # path safely restarts from page one rather than crossing cursor families.
    if timeline.get("edges") and not timeline_source:
        if any("ProfilePostsTab" in name for name in dl.harvested):
            timeline_source = "posts_tab"
        elif user_id:
            timeline_source = "graphql_page"

    page_info = timeline.get("page_info") or {}
    incomplete = (
        not timeline.get("edges")
        or len(timeline.get("edges") or []) < 12
        or not isinstance(timeline.get("page_info"), dict)
    )
    # A strong embedded grid's cursor belongs to the Polaris posts-tab
    # connection, not the old query_hash family: replay the harvested
    # query so page 2 uses a cursor of known source.
    needs_known_cursor = bool(
        page_info.get("has_next_page") and page_info.get("end_cursor")
        and timeline_source != "posts_tab")
    if (incomplete or needs_known_cursor) and \
            any("ProfilePostsTab" in name for name in dl.harvested):
        try:
            candidate = profile_next_page_posts_tab(dl, "")
            dl.router.mark("posts_tab", bool(candidate.get("edges")))
            candidate_info = candidate.get("page_info") or {}
            if _connection_richness(candidate) > _connection_richness(timeline) or (
                    needs_known_cursor
                    and len(candidate.get("edges") or [])
                    >= len(timeline.get("edges") or [])
                    and candidate_info.get("end_cursor")):
                timeline, timeline_source = candidate, "posts_tab"
        except (RouteClosed, IgdlError, ValueError, TypeError) as exc:
            errors.append(f"posts_tab first-page replay: {exc}")

    for route in ("profile_page", "web_profile_info", "posts_tab"):
        if dl.debug.get(route):
            log(f"  {route}: {dl.debug[route]}")
    if not user_id and not timeline.get("edges"):
        raise IgdlError(
            f"No anonymous profile data for @{username}. "
            + ("; ".join(errors) if errors else "The account may not exist or may be restricted.")
        )
    return user_id, is_private, timeline, timeline_source


def _replace_cursor(value, cursor):
    """Update cursor-like 'after' values in a copy of a harvested
    variables tree. Returns True when an 'after' key was found."""
    found = False
    if isinstance(value, dict):
        for key, child in list(value.items()):
            if key == "after":
                value[key] = cursor
                found = True
            elif _replace_cursor(child, cursor):
                found = True
    elif isinstance(value, list):
        for child in value:
            if _replace_cursor(child, cursor):
                found = True
    return found


def profile_next_page_posts_tab(dl: Downloader, cursor: str):
    queries = [(n, d, v) for n, (d, v) in dl.harvested.items() if "ProfilePostsTab" in n]
    if dl.profile_page_id:
        queries.insert(0, (
            "PolarisLoggedOutDesktopWWWProfilePostsTabContentQuery_connection",
            "28904005159232689",
            {"id": dl.profile_page_id, "first": 12,
             "after": cursor or None,
             "__relay_internal__pv__PolarisSEOIsCrawlerrelayprovider": False}))
    if not queries:
        return {}
    if cursor:
        # Later pages use a separate "_connection" query named in the JS bundles.
        if not dl.bundle_queries and dl.profile_html:
            harvest_bundles(dl, dl.profile_html)
        base = queries[0][2]
        queries = [(n, d, base) for n, d in dl.bundle_queries.items()
                   if "ProfilePostsTab" in n and "_connection" in n] + queries
    result = {}
    for name, doc_id, original in queries:
        variables = json.loads(json.dumps(original))
        if cursor:
            _replace_cursor(variables, cursor)
            variables.update(after=cursor, before=None, first=12, last=None)
        try:
            data = graphql_post(dl, "posts_tab", "/api/graphql", doc_id, name, variables)
        except (RouteClosed, IgdlError):
            continue
        payload = data.get("data") or data
        found = _named_connection(
            payload, "polaris_ordered_timeline_connection") \
            or _find_connection(payload) or {}
        log(f"  posts_tab {name}: edges={len(found.get('edges') or [])} {dl.debug.get('posts_tab', '')}")
        if found.get("edges"):
            result = found
            # The same cursor again means this query ignored it: try the next.
            if not cursor or (found.get("page_info") or {}).get("end_cursor") != cursor:
                return found
    return result


def profile_next_page_graphql(dl: Downloader, user_id: str, cursor: str):
    if not user_id:
        return {}
    variables = {"id": user_id, "first": 12, "after": cursor}
    url = (
        "https://www.instagram.com/graphql/query/?query_hash="
        "003056d32c2554def87228bc3fd9668a&variables="
        + urllib.parse.quote(json.dumps(variables, separators=(",", ":")))
    )
    data = json.loads(dl.router.fetch("graphql_page", url, kind="api"))
    return _find_timeline(data) or {}


def profile_next_page_feed(dl: Downloader, user_id: str, max_id: str):
    if not user_id:
        return {}
    url = f"https://i.instagram.com/api/v1/feed/user/{urllib.parse.quote(user_id)}/?count=12&max_id={urllib.parse.quote(str(max_id))}"
    data = json.loads(dl.router.fetch("feed_page", url, kind="api"))
    edges = [{"node": item} for item in (data.get("items") or []) if isinstance(item, dict)]
    return {
        "edges": edges,
        "page_info": {
            "has_next_page": bool(data.get("more_available")),
            "end_cursor": str(data.get("next_max_id") or ""),
        },
    }


def _tag_reels(edges):
    for edge in edges or []:
        node = edge.get("node") or {}
        node = node.get("media") or node
        if isinstance(node, dict):
            node["_reel"] = True
    return edges


def profile_reels_tab(dl: Downloader, username: str, max_pages: int = 500, user_id: str = ""):
    """Discover reels independently of the posts grid. Records in
    dl.reels_status whether the last page was really reached."""
    dl.reels_status = "not reached"
    try:
        page = dl.router.fetch("reels_tab", f"https://www.instagram.com/{username}/reels/", kind="page").decode("utf-8", "ignore")
    except (RouteClosed, IgdlError) as exc:
        dl.reels_status = f"reels page failed: {exc}"
        return []
    harvest_preloaders(dl, page)
    connection = None
    for blob in extract_json_blobs(page):
        for block in list(_embedded_query_data(blob)) or [blob]:
            candidate = _named_connection(
                block, "xdt_api__v1__clips__user__connection_v2") \
                or _find_connection(block)
            if candidate and candidate.get("edges"):
                connection = candidate
                break
        if connection:
            break

    queries = [(n, d, v) for n, (d, v) in dl.harvested.items() if "ProfileReelsTab" in n]
    info = (connection or {}).get("page_info") or {}
    if not connection or info.get("has_next_page") is not False:
        # The pagination query is often only named in the JS bundles.
        harvest_bundles(dl, page)
        base = queries[0][2] if queries else (
            {"data": {"target_user_id": user_id, "page_size": 12, "include_feed_video": True}} if user_id else None)
        if base is not None:
            for name, doc_id in dl.bundle_queries.items():
                if "ProfileReelsTab" in name and name not in dl.harvested:
                    variables = json.loads(json.dumps(base))
                    variables.setdefault("after", None)
                    variables.setdefault("first", 12)
                    queries.insert(0 if "_connection" in name else len(queries), (name, doc_id, variables))

    # gallery-dl pages reels through the logged-in-family
    # PolarisProfileReelsTabContentQuery_connection on /graphql/query;
    # the LoggedOut query lives on /api/graphql and does not page.
    # Keep each query on its own endpoint family.
    if user_id:
        queries.insert(0, (
            "PolarisProfileReelsTabContentQuery_connection",
            "7845543455542541",
            {"data": {"page_size": 12, "include_feed_video": True,
                      "target_user_id": user_id}}))
    if user_id and not any(d == "29285972954340351" for _, d, _ in queries):
        queries.append((
            "PolarisProfileReelsTabContentQuery_connection",
            "29285972954340351",
            {"after": None,
             "data": {"include_feed_video": True, "page_size": 12,
                      "target_user_id": user_id},
             "first": 12, "id": user_id}))

    def request(cursor):
        for name, doc_id, base_variables in queries:
            variables = json.loads(json.dumps(base_variables))
            if cursor:
                if not _replace_cursor(variables, cursor):
                    variables["after"] = cursor
                variables.setdefault("first", 12)
            endpoint = "/api/graphql" if "LoggedOut" in name \
                else "/graphql/query"
            try:
                data = graphql_post(dl, "reels_tab", endpoint, doc_id, name, variables)
            except (RouteClosed, IgdlError) as exc:
                dl.reels_status = f"query failed: {exc}"
                continue
            payload = data.get("data") or data
            found = _named_connection(
                payload, "xdt_api__v1__clips__user__connection_v2") \
                or _find_connection(payload)
            if found and found.get("edges"):
                return found
        return None

    if not connection:
        connection = request("")
    if not connection:
        dl.reels_status = "no reels data returned"
        return []
    edges, seen = list(connection["edges"]), set()
    for _ in range(max_pages):
        info = connection.get("page_info") or {}
        if info.get("has_next_page") is False:
            dl.reels_status = "complete"
            break
        cursor = str(info.get("end_cursor") or "")
        if not info.get("has_next_page") or not cursor or cursor in seen:
            dl.reels_status = "pagination info missing or repeated"
            break
        seen.add(cursor)
        connection = request(cursor)
        if not connection:
            dl.reels_status = f"next page not returned after {len(edges)} reels"
            break
        known = {_edge_code(e) for e in edges}
        edges.extend(e for e in connection["edges"]
                     if _edge_code(e) not in known)
    if dl.reels_status != "complete" and user_id:
        extra = _reels_mobile_clips(dl, user_id, edges)
        if extra:
            edges.extend(extra)
            dl.reels_status += f"; +{len(extra)} via mobile clips"
    dl.debug["reels_tab"] = f"edges={len(edges)} status={dl.reels_status}"
    return _tag_reels(edges)


def _edge_code(edge):
    node = (edge.get("node") or {}) if isinstance(edge, dict) else {}
    node = node.get("media") or node
    return node.get("code") or node.get("shortcode") or ""


def _reels_mobile_clips(dl, user_id, existing_edges, max_pages=100):
    """Fallback candidate from research (2026-12): the mobile clips
    endpoint paged anonymously in Sep 2026, other sources say it
    closed in Dec. Only tried when web reels pagination stalls;
    whatever it returns is deduped against what we already have."""
    known = {_edge_code(e) for e in existing_edges}
    found, max_id, seen = [], "", set()
    for _ in range(max_pages):
        form = {"target_user_id": user_id, "page_size": "12",
                "include_feed_video": "true"}
        if max_id:
            form["max_id"] = max_id
        try:
            raw = dl.router.fetch(
                "reels_clips", "https://i.instagram.com/api/v1/clips/user/",
                kind="api", data=urllib.parse.urlencode(form).encode(),
                extra_headers={
                    "Content-Type": "application/x-www-form-urlencoded",
                    "User-Agent": "Instagram 361.0.0.46.88 Android",
                    "X-IG-App-ID": "567067343352427"})
            data = json.loads(raw)
        except (RouteClosed, IgdlError, ValueError):
            break
        items = data.get("items") or []
        new = 0
        for item in items:
            media = item.get("media") or item if isinstance(item, dict) else {}
            code = media.get("code") or media.get("shortcode") or ""
            if code and code not in known:
                known.add(code)
                found.append({"node": media})
                new += 1
        paging = data.get("paging_info") or {}
        max_id = str(paging.get("max_id") or data.get("next_max_id") or "")
        if not items or not max_id or max_id in seen or \
                paging.get("more_available") is False:
            break
        seen.add(max_id)
    return found


def download_highlights(dl: Downloader, username: str):
    if not _valid_username(username):
        raise IgdlError("Invalid Instagram username.")
    page = dl.router.fetch("profile_page", f"https://www.instagram.com/{username}/", kind="page").decode("utf-8", "ignore")
    harvest_preloaders(dl, page)
    highlight_ids = []
    for pattern in (r'"highlight_reel_id"\s*:\s*"(\d+)"', r"highlight:(\d+)", r"/stories/highlights/(\d+)/"):
        for found in re.findall(pattern, page):
            if len(found) >= 10 and found not in highlight_ids:
                highlight_ids.append(found)
    log(f"@{username}: {len(highlight_ids)} public highlight ID(s) found")
    saved = 0
    for highlight_id in highlight_ids:
        items, seen = [], set()
        try:
            hpage = dl.router.fetch(
                "highlights", f"https://www.instagram.com/stories/highlights/{highlight_id}/", kind="page"
            ).decode("utf-8", "ignore")
            harvest_preloaders(dl, hpage)
            for blob in extract_json_blobs(hpage):
                collect_media(blob, items, seen)
            if not items:
                for name, (doc_id, variables) in dl.harvested.items():
                    if "HighlightsLoggedOut" in name:
                        data = graphql_post(dl, "highlights", "/api/graphql", doc_id, name, variables)
                        collect_media(data.get("data") or data, items, seen)
                        break
        except (RouteClosed, IgdlError, ValueError) as exc:
            log(f"  highlight {highlight_id}: {exc}")
            continue
        items = [item for item in items if item.kind in {"picture", "video"}]
        log(f"  highlight {highlight_id}: {len(items)} item(s)")
        for index, item in enumerate(items, 1):
            folder = _inside(Path(dl.out_dir).resolve(), Path(dl.out_dir).resolve() / username / "highlights" / highlight_id)
            try:
                _, was_skip = dl.download(item, folder, f"{index:02d}_{item.shortcode or item.media_id}")
                if not was_skip:
                    saved += 1
            except IgdlError as exc:
                log(f"  ! {exc}")
    log(f"Finished: saved {saved} highlight file(s) for @{username}")
    make_zip(dl.out_dir, username, "highlights")
    return saved


# ---------------------------------------------------------------------------
# Persistent state
# ---------------------------------------------------------------------------
def load_state(out_dir: Path, username: str):
    profile = _profile_dir(out_dir, username)
    path = profile / ".igdl-state.json"
    empty = {
        "version": STATE_VERSION,
        "done": {"all": [], "pictures": [], "videos": []},
        "cursors": {mode: {"cursor": "", "source": ""} for mode in ("all", "pictures", "videos")},
        "user_id": "",
        "routes": {},
    }
    if not path.exists():
        return path, empty
    try:
        state = json.loads(path.read_text("utf-8"))
        if not isinstance(state, dict):
            raise ValueError("state must be an object")
        version = _safe_int(state.get("version"), 1)
        done = state.get("done")
        if isinstance(done, list):
            done = {"all": done, "pictures": [], "videos": []}
        if not isinstance(done, dict):
            done = {}
        empty["done"] = {
            mode: list(dict.fromkeys(code for code in done.get(mode, []) if valid_shortcode(code)))[:500000]
            if isinstance(done.get(mode), list) else []
            for mode in ("all", "pictures", "videos")
        }
        cursors = state.get("cursors") if isinstance(state.get("cursors"), dict) else {}
        empty["cursors"] = {}
        for mode in ("all", "pictures", "videos"):
            entry = cursors.get(mode) if isinstance(cursors.get(mode), dict) else {}
            cursor = entry.get("cursor", "")
            source = entry.get("source", "")
            empty["cursors"][mode] = {
                "cursor": cursor[:4096] if isinstance(cursor, str) else "",
                "source": source if source in {"posts_tab", "graphql_page", "feed_page"} else "",
            }
        # An older shared cursor cannot be safely assigned to one mode/source.
        if version < 4:
            empty["cursors"] = {mode: {"cursor": "", "source": ""} for mode in ("all", "pictures", "videos")}
            if version < 3:
                empty["done"] = {"all": [], "pictures": [], "videos": []}
        uid = state.get("user_id", "")
        empty["user_id"] = uid if isinstance(uid, str) and uid.isdigit() else ""
        routes = state.get("routes") if isinstance(state.get("routes"), dict) else {}
        clean_routes = {}
        for name, stat in list(routes.items())[:200]:
            if not isinstance(name, str) or not isinstance(stat, dict):
                continue
            clean_routes[name[:80]] = {
                key: max(0, stat.get(key, 0)) if isinstance(stat.get(key, 0), (int, float)) else 0
                for key in ("ok", "fail", "limited", "cooldown")
            }
        empty["routes"] = clean_routes
        return path, empty
    except (OSError, ValueError, TypeError):
        broken = path.with_name(path.name + ".corrupt")
        try:
            if not broken.exists():
                path.replace(broken)
        except OSError:
            pass
        return path, empty


def save_state(path: Path, state: dict):
    path.parent.mkdir(parents=True, exist_ok=True)
    _inside(path.parent.parent, path)
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")
    temporary.replace(path)


# ---------------------------------------------------------------------------
# Bulk download processing
# ---------------------------------------------------------------------------
def download_items(dl, items, username, mode, shortcode, taken_at=0):
    saved = skipped = failed = 0
    stamp = time.strftime("%Y%m%d", time.gmtime(taken_at)) + "_" if taken_at else ""
    for index, item in enumerate(items, 1):
        if mode == "pictures" and item.kind != "picture":
            continue
        if mode == "videos" and item.kind != "video":
            continue
        folder = _profile_dir(dl.out_dir, username) / ("videos" if item.kind == "video" else "pictures")
        stem = f"{stamp}{shortcode}_{index:02d}" if len(items) > 1 else f"{stamp}{shortcode}"
        try:
            _, was_skip = dl.download(item, folder, stem)
            if was_skip:
                skipped += 1
            else:
                saved += 1
        except (IgdlError, OSError, urllib.error.URLError) as exc:
            if isinstance(exc, IgdlError) and ("403" in str(exc) or "404" in str(exc)) and shortcode:
                log(f"  ! {exc} - re-resolving post once...")
                try:
                    fresh = [candidate for candidate in fetch_post_media(dl, shortcode) if candidate.kind == item.kind]
                except Exception as resolve_exc:
                    log(f"  ! re-resolution failed: {resolve_exc}")
                    failed += 1
                    continue
                chosen = next((candidate for candidate in fresh if item.media_id and candidate.media_id == item.media_id), None)
                if chosen is None and fresh:
                    kind_index = sum(1 for old in items[:index] if old.kind == item.kind) - 1
                    chosen = fresh[min(max(kind_index, 0), len(fresh) - 1)]
                if chosen is not None:
                    try:
                        _, was_skip = dl.download(chosen, folder, stem)
                        if was_skip:
                            skipped += 1
                        else:
                            saved += 1
                        continue
                    except (IgdlError, OSError, urllib.error.URLError) as retry_exc:
                        log(f"  ! retry failed: {retry_exc}")
                        failed += 1
                        continue
            log(f"  ! {exc}")
            failed += 1
    return saved, skipped, failed


def _edge_node(edge):
    node = edge.get("node") or {} if isinstance(edge, dict) else {}
    if isinstance(node, dict) and isinstance(node.get("media"), dict):
        node = node["media"]
    return node if isinstance(node, dict) else {}


def _process_edges(dl, edges, username, mode, done, state, state_path, counters, limit=0):
    for edge in edges or []:
        if limit and counters["scanned"] >= limit:
            state["routes"] = dl.router.stats
            save_state(state_path, state)
            return True
        node = _edge_node(edge)
        shortcode = node.get("shortcode") or node.get("code") or ""
        if shortcode and not valid_shortcode(shortcode):
            log(f"Skipping invalid shortcode: {shortcode!r}")
            continue
        if not shortcode or shortcode in done:
            counters["already_done"] += 1
            continue
        counters["scanned"] += 1
        media_type = node.get("media_type")
        kind_label = {1: "picture", 2: "video", 8: "carousel"}.get(media_type, "post")
        if node.get("_reel") or node.get("product_type") in ("clips", "igtv"):
            kind_label = "video"
        if kind_label in counters["kind_counts"]:
            counters["kind_counts"][kind_label] += 1

        if (mode == "pictures" and kind_label == "video") or (mode == "videos" and kind_label == "picture"):
            log(f"[{counters['scanned']}] {shortcode} is {kind_label}; skipped in {mode} mode")
            done.add(shortcode)
            state["done"].setdefault(mode, [])
            if shortcode not in state["done"][mode]:
                state["done"][mode].append(shortcode)
            save_state(state_path, state)
            continue

        items, seen = [], set()
        collect_media(node, items, seen)
        children = node.get("carousel_media") or (node.get("edge_sidecar_to_children") or {}).get("edges") or []
        expected = _safe_int(node.get("carousel_media_count"))
        is_carousel = media_type == 8 or node.get("__typename") == "GraphSidecar" or expected > 1
        unsure = (kind_label == "post" and node.get("__typename") not in ("GraphImage", "GraphVideo")) or (
            is_carousel and (not children or len(children) < expected))
        partial = False
        if not items or unsure:
            log(f"[{counters['scanned']}] {shortcode}: grid data may be incomplete; reading the post itself...")
            try:
                full = fetch_post_media(dl, shortcode, min_items=max(expected, 1))
            except Exception as exc:
                log(f"  ! resolution failed: {exc}")
                full = []
            if full and len(full) >= max(expected, 1):
                items = full
            else:
                partial = True
                items = full if len(full) > len(items) else items
        resolved = []
        for item in items:
            if item.kind == "video-page":
                if mode != "pictures":
                    try:
                        resolved.extend(fetch_post_media(dl, item.url, expect_video=True))
                    except Exception as exc:
                        log(f"  ! reel resolution failed: {exc}")
            else:
                resolved.append(item)
        new_saved, new_skipped, new_failed = download_items(
            dl, resolved, username, mode, shortcode,
            _safe_int(node.get("taken_at_timestamp") or node.get("taken_at")),
        )
        counters["saved"] += new_saved
        counters["skipped"] += new_skipped
        if partial:
            new_failed += 1
        counters["failed"] = counters.get("failed", 0) + new_failed
        if new_failed:
            log(f"[{counters['scanned']}] {shortcode}: {new_failed} item(s) failed; not marked done")
        matching = [item for item in resolved if mode == "all" or item.kind == ("picture" if mode == "pictures" else "video")]
        if resolved and not matching and kind_label == "post":
            counters["other_type"] = True
            log(f"[{counters['scanned']}] {shortcode}: only non-matching media resolved; not marked done")
        elif resolved and not new_failed:
            done.add(shortcode)
            state["done"].setdefault(mode, [])
            if shortcode not in state["done"][mode]:
                state["done"][mode].append(shortcode)
        else:
            log(f"[{counters['scanned']}] {shortcode}: no confirmed media; will retry next run")
        state["routes"] = dl.router.stats
        save_state(state_path, state)
        log(f"[{counters['scanned']}] {shortcode} processed (saved {new_saved}, skipped {new_skipped}, failed {new_failed})")
    return bool(limit and counters["scanned"] >= limit)


def head_of(number, total, code, is_reel):
    tag = color("Reel", G) if is_reel else color("Post", Y)
    return f"{color(f'#[{number:04d}]', B)} {tag} {code}"


def make_zip(out_dir: Path, username: str, content: str):
    """Pack a profile's downloaded files into <username>_<content>.zip."""
    root = Path(out_dir).expanduser().resolve()
    profile = _profile_dir(out_dir, username)
    folders = {"all": ("pictures", "videos"), "pictures": ("pictures",),
               "videos": ("videos",), "highlights": ("highlights",)}[content]
    files = sorted(
        f for name in folders for f in (profile / name).rglob("*")
        if f.is_file() and not f.is_symlink()
        and f.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp", ".mp4", ".mkv"})
    if not files:
        print(color("No files to put in a ZIP.", X))
        return None
    target = root / f"{username}_{content}.zip"
    tmp = target.with_name(target.name + ".tmp")
    try:
        # Photos and videos are already compressed, so just store them.
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_STORED) as archive:
            for f in files:
                archive.write(f, f"{username}/{f.relative_to(profile).as_posix()}")
        tmp.replace(target)
    except OSError as exc:
        tmp.unlink(missing_ok=True)
        print(color(f"ZIP failed: {exc}", Z))
        return None
    print(color(f"ZIP: {target}  ({len(files)} files)", F))
    return target


def download_bulk(dl, username, mode, limit):
    if not _valid_username(username):
        raise IgdlError("Invalid Instagram username.")
    if mode not in {"all", "pictures", "videos"}:
        raise IgdlError("Mode must be all, pictures, or videos.")
    limit = max(0, _safe_int(limit))
    state_path, state = load_state(dl.out_dir, username)
    if getattr(dl, "rescan", False):
        state["done"] = {"all": [], "pictures": [], "videos": []}
        state["cursors"] = {m: {"cursor": "", "source": ""} for m in ("all", "pictures", "videos")}
    posts_complete = False
    dl.router.stats.update(state.get("routes") or {})
    done = set(state["done"].get("all", [])) | set(state["done"].get(mode, []))
    log(f"Bulk @{username}: mode={mode}, already done: {len(done)} post(s).")

    user_id, is_private, first_timeline, first_source = profile_first_page(dl, username)
    if is_private:
        raise IgdlError(f"@{username} is private. No anonymous surface serves private posts.")
    user_id = user_id or state.get("user_id", "")
    state["user_id"] = user_id
    mode_cursor = state["cursors"][mode]
    cursor = mode_cursor["cursor"]
    source = mode_cursor["source"]
    if cursor:
        timeline = None
        log(f"Resuming {mode} from saved cursor (source: {source or 'unknown'}).")
    else:
        timeline = first_timeline
        source = first_source
        mode_cursor["source"] = first_source

    counters = {
        "scanned": 0, "saved": 0, "skipped": 0, "already_done": 0,
        "kind_counts": {"picture": 0, "video": 0, "carousel": 0},
    }
    seen_cursors = set()
    restarted = False
    PROBLEMS.clear()
    queue, posts_found, reels_found = [], set(), set()
    tried_fallback = set()

    def collect(edges, found):
        for edge in edges or []:
            node = _edge_node(edge)
            code = node.get("code") or node.get("shortcode") or ""
            if code and code not in posts_found and code not in reels_found:
                found.add(code)
                queue.append(edge)
        if _TTY and not VERBOSE:
            sys.stdout.write("\r" + counts_line(len(posts_found), len(reels_found)) + "\033[K")
            sys.stdout.flush()

    # Each run rediscovers from page one; finished posts are skipped later.
    for entry in state["cursors"].values():
        entry["cursor"] = entry["source"] = ""
    cursor, timeline, source = "", first_timeline, first_source

    # Reels form a separate public tab. Process its discovered entries without
    # altering the posts-grid cursor. If the tab has no pagination data, only
    # the entries actually returned by Instagram can be processed.
    if mode in ("videos", "all"):
        reels_edges = profile_reels_tab(dl, username, user_id=user_id)
        if reels_edges:
            collect(reels_edges, reels_found)

    if timeline is not None and not timeline.get("edges"):
        timeline = None  # Empty profile shell: let the pagination routes try page one.

    while True:
        if limit and sum(1 for c in posts_found | reels_found if c not in done) >= limit:
            break

        if timeline is None:
            timeline = {}
            routes = [source] if cursor and source in {"posts_tab", "graphql_page", "feed_page"} else (
                ["posts_tab", "graphql_page", "feed_page"] if not cursor else []
            )
            ready = dl.router.order(routes)
            for route in ready:
                try:
                    if route == "posts_tab":
                        timeline = profile_next_page_posts_tab(dl, cursor)
                    elif route == "graphql_page":
                        timeline = profile_next_page_graphql(dl, user_id, cursor)
                    else:
                        timeline = profile_next_page_feed(dl, user_id, cursor)
                    dl.router.mark(route, bool(timeline.get("edges")))
                except RouteClosed as exc:
                    log(f"  {route} closed (HTTP {exc.status}); keeping cursor")
                    continue
                except (IgdlError, ValueError, TypeError) as exc:
                    log(f"  {route} failed: {exc}")
                    continue
                if timeline.get("edges"):
                    source = route
                    mode_cursor["source"] = route
                    break

            if not timeline.get("edges") and cursor and routes and not ready:
                wait_s = dl.router.cooldown_wait(routes)
                log(f"Pagination route is cooling down ({wait_s:.0f}s). Cursor kept; rerun later.")
                state["routes"] = dl.router.stats
                save_state(state_path, state)
                break

            if not timeline.get("edges") and cursor and not restarted:
                log("Saved cursor did not return a page; restarting at page one and skipping completed posts.")
                restarted = True
                cursor = ""
                mode_cursor["cursor"] = ""
                mode_cursor["source"] = first_source
                source = first_source
                timeline = first_timeline
                if timeline and timeline.get("edges"):
                    continue
                timeline = None
                # A missing source cannot safely consume an old cursor.
                routes = dl.router.order(["posts_tab", "graphql_page", "feed_page"])
                got_first = False
                for route in routes:
                    try:
                        if route == "posts_tab":
                            candidate = profile_next_page_posts_tab(dl, "")
                        elif route == "graphql_page":
                            candidate = profile_next_page_graphql(dl, user_id, "")
                        else:
                            candidate = profile_next_page_feed(dl, user_id, "")
                        if candidate.get("edges"):
                            timeline = candidate
                            source = route
                            mode_cursor["source"] = route
                            got_first = True
                            break
                    except (IgdlError, RouteClosed, ValueError, TypeError):
                        continue
                if got_first:
                    continue
                log("Could not restart pagination from a first page; progress and cursor state retained.")
                break

            if not timeline.get("edges"):
                log("No next page was returned by the available pagination route(s).")
                state["routes"] = dl.router.stats
                save_state(state_path, state)
                break

        collect(timeline.get("edges"), posts_found)

        page_info = timeline.get("page_info") or {}
        next_cursor = str(page_info.get("end_cursor") or "")
        has_next = bool(page_info.get("has_next_page") and next_cursor)
        mode_cursor["cursor"] = ""
        mode_cursor["source"] = ""
        state["routes"] = dl.router.stats
        save_state(state_path, state)
        if not has_next:
            posts_complete = page_info.get("has_next_page") is False
            break
        if next_cursor in seen_cursors:
            for other in ("feed_page", "graphql_page"):
                if other in tried_fallback or other == source:
                    continue
                tried_fallback.add(other)
                source = other
                break
            else:
                other = ""
            if other:
                timeline = None
                continue
            log("Pagination did not advance: Instagram kept answering the same page to this logged-out visitor.")
            mode_cursor["cursor"] = ""
            mode_cursor["source"] = ""
            save_state(state_path, state)
            break
        seen_cursors.add(next_cursor)
        cursor = next_cursor
        timeline = None

    if _TTY and not VERBOSE:
        sys.stdout.write("\r\033[K")
    print(counts_line(len(posts_found), len(reels_found)))

    pending = [e for e in queue if (_edge_node(e).get("code") or _edge_node(e).get("shortcode")) not in done]
    counters["already_done"] = len(queue) - len(pending)
    if limit:
        pending = pending[:limit]
    discovery_problems = list(PROBLEMS)
    for number, edge in enumerate(pending, 1):
        node = _edge_node(edge)
        code = node.get("code") or node.get("shortcode")
        before = (counters["saved"], counters["skipped"], counters.get("failed", 0))
        PROBLEMS.clear()
        _process_edges(dl, [edge], username, mode, done, state, state_path, counters)
        new_saved = counters["saved"] - before[0]
        global hit
        hit += new_saved
        new_failed = counters.get("failed", 0) - before[2]
        if counters.pop("other_type", False) and not new_failed:
            print(f"{head_of(number, len(pending), code, code in reels_found)}  {color('SKIP (no ' + mode + ' in this post)', C)}")
            continue
        if code not in done and not new_failed:  # nothing usable came back
            new_failed = 1
            counters["failed"] = before[2] + 1
        head = head_of(number, len(pending), code, code in reels_found)
        if new_failed:
            reason = PROBLEMS[-1] if PROBLEMS else (
                "Instagram returned no media, or only part of the carousel, to a logged-out visitor")
            label = color(f"PARTIAL +{new_saved}", S) if new_saved else color('FAILED', E)
            print(f"{head}  {label}  {color(short_reason(reason), X)}")
        elif new_saved:
            print(f"{head}  {color(f'OK +{new_saved}', F)}  {color(f'Hit: {hit}', A)}")
        else:
            label = "SKIP (already saved)" if counters["skipped"] > before[1] else (
                "SKIP (video, not wanted in pictures mode)" if mode == "pictures" else
                "SKIP (no video in this post)" if mode == "videos" else "SKIP (nothing to save)")
            print(f"{head}  {color(label, C)}")
    state["routes"] = dl.router.stats
    save_state(state_path, state)

    reels = dl.reels_status if mode in ("videos", "all") else "not requested"
    failed = counters.get("failed", 0)
    complete = posts_complete and reels in ("complete", "not requested") and not failed
    print(color(f"Saved: {counters['saved']}", F) + f"  Already had: {counters['skipped'] + counters['already_done']}  "
          + color(f"Failed: {failed}", E if failed else F))
    print(color("COMPLETE", F) if complete else color("INCOMPLETE (some items may be missing)", S))
    if not complete:
        reasons = []
        if not posts_complete:
            reasons.append("Posts: " + (discovery_problems[-1] if discovery_problems else
                           "Instagram did not confirm the last page (stopped early, limit, or no next page given to logged-out visitors)"))
        if reels not in ("complete", "not requested"):
            reasons.append("Reels: " + reels)
        if failed:
            reasons.append(f"{failed} item(s) failed, see the FAILED lines")
        if limit:
            reasons.append(f"--limit {limit} was used")
        for reason in reasons:
            print(color("  - " + short_reason(reason), X))
    make_zip(dl.out_dir, username, mode)
    log(f"Discovery - posts complete: {posts_complete}; reels: {reels}")
    log("Route scores:\n" + dl.router.summary())


# ---------------------------------------------------------------------------
# Diagnostics and CLI
# ---------------------------------------------------------------------------
def probe(dl: Downloader, target: str):
    shortcode = parse_shortcode(target)
    if shortcode:
        print(f"Probing post surfaces for {shortcode} (no download):")
        expect_video = _is_reel_url(target)
        items = fetch_post_media(dl, shortcode, probe=True, expect_video=expect_video)
        print(
            f"Result: {len(items)} item(s) "
            f"({sum(item.kind == 'video' for item in items)} video, "
            f"{sum(item.kind == 'picture' for item in items)} picture)"
        )
    else:
        username = parse_username(target)
        if not username:
            raise IgdlError("Probe target is neither a valid Instagram post URL nor a username.")
        print(f"Probing profile surfaces for @{username} (no download):")
        try:
            user_id, is_private, timeline, source = profile_first_page(dl, username)
            edges = timeline.get("edges") or []
            print(
                f"  first page: user_id={user_id or '?'} private={is_private} "
                f"posts={len(edges)} source={source or '?'} "
                f"has_next={bool((timeline.get('page_info') or {}).get('has_next_page'))}"
            )
            reels = profile_reels_tab(dl, username)
            print(f"  reels_tab: {len(reels)} item(s) ({dl.debug.get('reels_tab', '')})")
        except IgdlError as exc:
            print(f"  {exc}")
    print("Route scores:\n" + dl.router.summary())


def download_profile_pic(dl: Downloader, username: str):
    """Download the profile picture at the largest size returned."""
    url = ""
    info = {}
    try:
        profile_first_page(dl, username)
        info = dl.profile_user_data or {}
    except IgdlError:
        info = dl.profile_user_data or {}
    candidates = [
        (info.get("hd_profile_pic_url_info") or {}).get("url"),
        info.get("profile_pic_url_hd"),
        info.get("profile_pic_url"),
    ]
    url = next((u for u in candidates if u), "")
    if not url and dl.profile_html:
        match = re.search(
            r'"profile_pic_url_hd"\s*:\s*"(https://[^"]+)"',
            dl.profile_html.replace("\\/", "/"))
        if match:
            url = html_lib.unescape(match.group(1))
    if not url:
        page = dl.router.fetch(
            "profile_page", f"https://www.instagram.com/{username}/",
            kind="page").decode("utf-8", "ignore")
        match = re.search(
            r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)',
            page) or re.search(
            r'"profile_pic_url(?:_hd)?"\s*:\s*"(https://[^"]+)"',
            page.replace("\\/", "/"))
        if match:
            url = html_lib.unescape(match.group(1))
    if not url:
        raise IgdlError(
            f"No profile picture returned anonymously for @{username}.")
    folder = _profile_dir(dl.out_dir, username)
    item = MediaItem("picture", url, shortcode=username)
    target, already = dl.download(item, folder, f"{username}_profile")
    print(color(f"Saved: {0 if already else 1}", F)
          + (f"  Already had: 1" if already else "")
          + f"  in {folder}")
    counts = []
    for label, key in (("Posts", "media_count"),
                       ("Followers", "follower_count"),
                       ("Following", "following_count")):
        if info.get(key) is not None:
            counts.append(f"{label}: {info[key]}")
    if counts:
        print("  ".join(counts))
    return target


def download_stories(dl: Downloader, username: str, bulk: bool = False):
    """Current public stories; bulk also pulls every highlight.

    Instagram rarely returns live stories to logged-out visitors,
    so this tries the story page, then the indown resolver, and
    reports honestly when nothing is returned.
    """
    items, seen = [], set()
    try:
        page = dl.router.fetch(
            "stories", f"https://www.instagram.com/stories/{username}/",
            kind="page").decode("utf-8", "ignore")
        harvest_preloaders(dl, page)
        for blob in extract_json_blobs(page):
            collect_media(blob, items, seen)
        items = [i for i in items if i.kind in ("picture", "video")]
    except (RouteClosed, IgdlError):
        items = []
    if not items:
        try:
            form = urllib.parse.urlencode({
                "q": f"https://www.instagram.com/stories/{username}/",
                "vt": "story", "t": "media", "lang": "en",
                "v": "v2"}).encode()
            raw = dl.router.fetch(
                "indown", "https://indown.net/api/ajaxSearch", kind="api",
                referer="https://indown.net/", data=form,
                extra_headers={
                    "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                    "X-Requested-With": "XMLHttpRequest",
                    "Origin": "https://indown.net"})
            data = json.loads(raw)
            for href in re.findall(r'href=["\'](https://[^"\']+)["\']',
                                   data.get("data") or ""):
                href = html_lib.unescape(href)
                token = re.search(
                    r"token=([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)",
                    href)
                url = _jwt_media_url(token.group(1)) if token else href
                host = urllib.parse.urlsplit(url).hostname or ""
                if not (_host_is(host, "fbcdn.net")
                        or _host_is(host, "cdninstagram.com")):
                    continue
                path = urllib.parse.urlsplit(url).path
                if path in seen:
                    continue
                seen.add(path)
                kind = "video" if path.lower().endswith(
                    (".mp4", ".mov")) else "picture"
                items.append(MediaItem(kind, url, shortcode=username))
        except (RouteClosed, IgdlError, ValueError):
            pass
    saved = skipped = 0
    folder = _profile_dir(dl.out_dir, username) / "stories"
    for index, item in enumerate(items, 1):
        try:
            _, already = dl.download(item, folder, f"story_{index:02d}")
            if already:
                skipped += 1
            else:
                saved += 1
        except IgdlError as exc:
            log(f"  ! {exc}")
    if items:
        print(color(f"Saved: {saved}", F)
              + (f"  Already had: {skipped}" if skipped else "")
              + f"  in {folder}")
    else:
        print(color(f"No current stories returned anonymously for "
                    f"@{username} (none posted, expired, or login-walled).", S))
    if bulk:
        print("Bulk stories: downloading all public highlights...")
        download_highlights(dl, username)
    return saved


def interactive(dl: Downloader):
    print(color("1)", E) + " " + color("One post / reel link", Y))
    print(color("2)", E) + " " + color("Bulk profile - all pictures and videos", G))
    print(color("3)", E) + " " + color("Bulk profile - pictures only", F))
    print(color("4)", E) + " " + color("Bulk profile - videos only", B))
    print(color("5)", E) + " " + color("Probe surfaces (no download)", C))
    print(color("6)", E) + " " + color("Bulk highlights (publicly returned only)", S))
    print(color("7)", E) + " " + color("Profile picture (HD)", A))
    print(color("8)", E) + " " + color("Stories (current, public)", Y))
    print(color("9)", E) + " " + color("Bulk stories (current + all highlights)", G))
    choice = input(color("Choose 1-9: ", X)).strip()
    if choice == "1":
        download_single(dl, input(color("Paste post/reel link: ", X)).strip())
    elif choice in ("2", "3", "4"):
        username = parse_username(input(color("Username: ", X)))
        if not username:
            raise IgdlError("Invalid Instagram username.")
        mode = {"2": "all", "3": "pictures", "4": "videos"}[choice]
        download_bulk(dl, username, mode, 0)
    elif choice == "5":
        probe(dl, input(color("Post link or username: ", X)).strip())
    elif choice == "6":
        username = parse_username(input(color("Username: ", X)))
        if not username:
            raise IgdlError("Invalid Instagram username.")
        download_highlights(dl, username)
    elif choice == "7":
        username = parse_username(input(color("Username: ", X)))
        if not username:
            raise IgdlError("Invalid Instagram username.")
        download_profile_pic(dl, username)
    elif choice in ("8", "9"):
        username = parse_username(input(color("Username: ", X)))
        if not username:
            raise IgdlError("Invalid Instagram username.")
        download_stories(dl, username, bulk=(choice == "9"))
    else:
        print(color("Unknown choice.", Z))


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Anonymous public Instagram media downloader (standard library only)."
    )
    parser.add_argument("args", nargs="*", help="post/reel URL, or: bulk <username> <all|pictures|videos>")
    parser.add_argument("--out", default="instagram_downloads", help="output directory")
    parser.add_argument("--verbose", action="store_true", help="show internal details")
    parser.add_argument("--rescan", action="store_true", help="bulk: recheck posts already marked done (existing files are kept)")
    parser.add_argument("--limit", type=int, default=0, help="bulk maximum posts to scan (0 = all)")
    parser.add_argument("--delay", type=float, default=2.0, help="starting delay between requests")
    parser.add_argument("--probe", action="store_true", help="inspect available surfaces without downloading")
    ns = parser.parse_args(argv)
    if ns.delay < 0:
        parser.error("--delay cannot be negative")
    if ns.limit < 0:
        parser.error("--limit cannot be negative")
    dl = Downloader(Path(ns.out), router=Router(delay=ns.delay))
    dl.rescan = ns.rescan
    global VERBOSE
    VERBOSE = ns.verbose
    try:
        if ns.probe:
            if not ns.args:
                parser.error("--probe needs a post URL or username")
            probe(dl, ns.args[0])
        elif not ns.args:
            interactive(dl)
        elif ns.args[0] == "profile":
            if len(ns.args) < 2 or not parse_username(ns.args[1]):
                parser.error("usage: igdl.py profile <username>")
            download_profile_pic(dl, parse_username(ns.args[1]))
        elif ns.args[0] in ("stories", "bulk-stories"):
            if len(ns.args) < 2 or not parse_username(ns.args[1]):
                parser.error("usage: igdl.py stories <username>")
            download_stories(dl, parse_username(ns.args[1]),
                             bulk=(ns.args[0] == "bulk-stories"))
        elif ns.args[0] == "bulk":
            if len(ns.args) < 3 or ns.args[2] not in {"all", "pictures", "videos"}:
                parser.error("usage: igdl.py bulk <username> <all|pictures|videos>")
            username = parse_username(ns.args[1])
            if not username:
                parser.error("invalid username")
            download_bulk(dl, username, ns.args[2], ns.limit)
        else:
            download_single(dl, ns.args[0])
    except IgdlError as exc:
        print(color(f"\nERROR: {exc}", E), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\nInterrupted - progress state is saved where applicable.")
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
