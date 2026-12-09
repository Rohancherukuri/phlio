"""
Open song metadata from MusicBrainz (https://musicbrainz.org, CC0 data, free,
no key) and cover art from the Cover Art Archive.

Used to enrich a track's details with what the open music encyclopedia knows:
the recording's MBID, first release date, album, label, ISRC and community
tags. MusicBrainz asks clients to send a descriptive User-Agent and stay
around one request a second, so lookups are serialized, short-timeout and
cached (misses included). A failed lookup just means no enrichment.
"""

from __future__ import annotations

import asyncio
import logging
import time
from typing import Any

import httpx

from app.domains.stream.lyrics import same_song

log = logging.getLogger("phlio.musicbrainz")

_BASE = "https://musicbrainz.org/ws/2"
_TTL_FOUND, _TTL_MISSING = 7 * 86400, 86400
_cache: dict[str, tuple[float, dict[str, Any] | None]] = {}
_CACHE_MAX = 3000
_lock = asyncio.Lock()
_last = 0.0
_http: httpx.AsyncClient | None = None


def _client() -> httpx.AsyncClient:
    global _http
    if _http is None or _http.is_closed:
        _http = httpx.AsyncClient(timeout=httpx.Timeout(5, connect=3),
                                  headers={"User-Agent": "Phlio/1.0 (https://phlio.app; Phlio Stream)",
                                           "Accept": "application/json"})
    return _http


def _quote(text: str) -> str:
    return '"' + text.replace("\\", " ").replace('"', " ")[:120] + '"'


def _summary(rec: dict[str, Any]) -> dict[str, Any]:
    releases = [r for r in rec.get("releases") or [] if isinstance(r, dict)]
    official = [r for r in releases if r.get("status") == "Official"] or releases
    official.sort(key=lambda r: r.get("date") or "9999")
    first = official[0] if official else {}
    group = first.get("release-group") or {}
    labels = [li.get("label", {}).get("name") for li in first.get("label-info") or [] if isinstance(li, dict)]
    tags = sorted((t for t in rec.get("tags") or [] if isinstance(t, dict) and t.get("name")),
                  key=lambda t: -int(t.get("count") or 0))
    release_id = first.get("id")
    return {
        "mbid": rec.get("id"),
        "url": f"https://musicbrainz.org/recording/{rec.get('id')}",
        "first_release": rec.get("first-release-date") or first.get("date"),
        "album": first.get("title"),
        "album_type": group.get("primary-type"),
        "country": first.get("country"),
        "label": next((n for n in labels if n), None),
        "isrcs": [i for i in rec.get("isrcs") or [] if isinstance(i, str)][:3],
        "tags": [t["name"] for t in tags[:8]],
        "cover_url": f"https://coverartarchive.org/release/{release_id}/front-500" if release_id else None,
    }


async def recording_for(title: str, artist: str, duration_s: int | None = None) -> dict[str, Any] | None:
    """Best MusicBrainz recording for (title, artist), or None."""
    title, artist = title.strip(), artist.strip()
    if not title or not artist:
        return None
    key = f"{title.lower()}|{artist.lower()}"
    hit = _cache.get(key)
    if hit and time.monotonic() - hit[0] < (_TTL_FOUND if hit[1] else _TTL_MISSING):
        return hit[1]
    global _last
    try:
        async with _lock:  # ~1 request a second, as MusicBrainz asks
            wait = 1.0 - (time.monotonic() - _last)
            if wait > 0:
                await asyncio.sleep(wait)
            _last = time.monotonic()
            res = await _client().get(f"{_BASE}/recording", params={
                "query": f"recording:{_quote(title)} AND artist:{_quote(artist)}",
                "fmt": "json", "limit": "5", "inc": "releases+isrcs+tags"})
        res.raise_for_status()
        rows = res.json().get("recordings") or []
    except (httpx.HTTPError, ValueError) as exc:
        log.info("musicbrainz.lookup_failed %s", type(exc).__name__)
        return None  # don't cache transient failures
    best = None
    for rec in rows:
        if not isinstance(rec, dict) or int(rec.get("score") or 0) < 85:
            continue
        credit = " ".join(a.get("name", "") for a in rec.get("artist-credit") or [] if isinstance(a, dict))
        if not same_song(title, artist, rec.get("title", ""), credit):
            continue
        length = rec.get("length")
        if duration_s and isinstance(length, int) and abs(length / 1000 - duration_s) > 15:
            continue
        best = _summary(rec)
        break
    if len(_cache) >= _CACHE_MAX:
        for k in list(_cache)[: _CACHE_MAX // 10]:
            _cache.pop(k, None)
    _cache[key] = (time.monotonic(), best)
    return best
