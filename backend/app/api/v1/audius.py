"""
Audius music for Phlio Stream (https://docs.audius.co/api).

The app reaches Audius through these endpoints, not directly, so that:

* **The credentials stay on the server.** Audius issues an API key (public,
  identifies the app) and a bearer token (secret: never ship it in an APK)
  at https://api.audius.co/plans. Both are read from ``AUDIUS_API_KEY`` /
  ``AUDIUS_BEARER_TOKEN``; without them requests go out anonymously with
  ``app_name`` only, which Audius rate-limits more tightly.
* **Responses are cached.** Charts change slowly, and every user asking for
  "trending this week" would otherwise each spend from the plan's quota
  (free plan: 10 req/s, 500k/month). A small in-process TTL cache answers
  repeats instantly.
* **Only catalogue reads are possible.** Paths are matched against an
  allowlist and only known query parameters are forwarded, so the endpoint
  can't be used as an open proxy into the Audius API.

Endpoints (all under ``/api/v1/music/audius``):

``GET /{audius path}``
    A read from the allowlist below (signed-in users). The Audius JSON
    envelope ``{"data": ...}`` is returned unchanged.
``GET /stream/{track_id}``
    ``307`` redirect to the track's audio on an Audius content node. Public,
    because the audio player can't attach the session token; rate-limited
    per client IP. The resolved URL is cached for a few minutes.
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from typing import Any

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse, RedirectResponse, Response

from app.api.deps import get_container, get_current_user
from app.infrastructure.security.guard import client_ip

log = logging.getLogger("phlio.audius")
router = APIRouter(prefix="/music/audius", tags=["music"])

_ID = r"[A-Za-z0-9]{1,32}"
#: (path pattern, cache seconds). Anything else is a 404.
_ALLOWED: list[tuple[re.Pattern[str], int]] = [
    (re.compile(r"tracks/trending(/underground)?"), 600),
    (re.compile(r"tracks/search"), 120),
    (re.compile(rf"tracks/{_ID}"), 600),
    (re.compile(r"users/search"), 120),
    (re.compile(rf"users/{_ID}"), 600),
    (re.compile(rf"users/{_ID}/(tracks|related)"), 600),
    (re.compile(r"playlists/trending"), 600),
    (re.compile(rf"playlists/{_ID}(/tracks)?"), 600),
]
#: Query parameters passed through to Audius (values are length-capped).
_PARAMS = {"time", "genre", "limit", "offset", "query", "sort", "sort_method", "sort_direction"}
_TRACK_ID = re.compile(_ID)

_CACHE_MAX = 500
_STREAM_TTL = 300  # content-node URLs are signed and expire; keep them briefly


class _TTLCache:
    """Small LRU-ish cache: key -> (expires_at, value)."""

    def __init__(self, size: int) -> None:
        self.size = size
        self.items: dict[str, tuple[float, Any]] = {}

    def get(self, key: str) -> Any | None:
        hit = self.items.get(key)
        if hit is None:
            return None
        if hit[0] < time.monotonic():
            self.items.pop(key, None)
            return None
        return hit[1]

    def put(self, key: str, value: Any, ttl: float) -> None:
        if len(self.items) >= self.size:
            now = time.monotonic()
            self.items = {k: v for k, v in self.items.items() if v[0] > now}
            while len(self.items) >= self.size:
                self.items.pop(next(iter(self.items)))
        self.items[key] = (time.monotonic() + ttl, value)


_responses = _TTLCache(_CACHE_MAX)
_streams = _TTLCache(_CACHE_MAX)
_http: httpx.AsyncClient | None = None


def _client() -> httpx.AsyncClient:
    """One shared HTTP client (connection reuse to Audius)."""
    global _http
    if _http is None or _http.is_closed:
        _http = httpx.AsyncClient(timeout=httpx.Timeout(15, connect=8),
                                  headers={"User-Agent": "Phlio/1.0 (+https://phlio.app)"})
    return _http


def _auth(settings) -> tuple[dict[str, str], dict[str, str]]:
    """(headers, query) identifying Phlio to Audius."""
    headers: dict[str, str] = {}
    query = {"app_name": settings.audius_app_name}
    if settings.audius_bearer_token:
        headers["Authorization"] = f"Bearer {settings.audius_bearer_token}"
    if settings.audius_api_key:
        query["api_key"] = settings.audius_api_key
    return headers, query


def _hosts(settings) -> list[str]:
    return [h.rstrip("/") for h in (settings.audius_api_url, settings.audius_fallback_url) if h]


@router.get("/stream/{track_id}")
async def stream(track_id: str, request: Request, c=Depends(get_container)):
    """Redirects the audio player to the track's audio file."""
    if not _TRACK_ID.fullmatch(track_id):
        raise HTTPException(404, "Unknown track.")
    await c.cache.rate_limit(client_ip(request) or "?", "audius-stream", 240)
    cached = _streams.get(track_id)
    if cached:
        return RedirectResponse(cached, status_code=307)
    headers, query = _auth(c.settings)
    last_error = "unavailable"
    for host in _hosts(c.settings):
        try:
            res = await _client().get(f"{host}/tracks/{track_id}/stream", headers=headers,
                                      params={**query, "no_redirect": "true"}, follow_redirects=False)
        except httpx.HTTPError as exc:
            last_error = type(exc).__name__
            continue
        target: str | None = None
        if res.status_code in (301, 302, 303, 307, 308):
            target = res.headers.get("location")
        elif res.status_code == 200 and "json" in res.headers.get("content-type", ""):
            data = res.json().get("data")
            target = data if isinstance(data, str) else None
        elif res.status_code in (403, 404):
            raise HTTPException(404, "This track can't be streamed.")
        else:
            last_error = f"HTTP {res.status_code}"
        if target and target.startswith("https://"):
            _streams.put(track_id, target, _STREAM_TTL)
            return RedirectResponse(target, status_code=307)
    log.warning("audius.stream_failed track=%s reason=%s", track_id, last_error)
    raise HTTPException(502, "Audius is not reachable right now.")


async def audius_get(settings, path: str, params: dict[str, str] | None = None, ttl: float = 600) -> Any:
    """One cached Audius read (``{"data": ...}`` body). Also used by similarity search.

    Raises HTTPException: 404 when Audius has no such item, 503/502 when
    Audius is busy, rejects the credentials, or can't be reached.
    """
    params = {k: str(v)[:200] for k, v in sorted((params or {}).items())}
    key = path + "?" + "&".join(f"{k}={v}" for k, v in params.items())
    cached = _responses.get(key)
    if cached is not None:
        return cached
    headers, query = _auth(settings)
    last: str = "unavailable"
    for host in _hosts(settings):
        try:
            res = await _client().get(f"{host}/{path}", headers=headers, params={**query, **params})
        except httpx.HTTPError as exc:
            last = type(exc).__name__
            continue
        if res.status_code == 404:
            raise HTTPException(404, "Not found on Audius.")
        if res.status_code == 429:
            raise HTTPException(503, "Audius is busy. Try again in a moment.", headers={"Retry-After": "10"})
        if res.status_code in (401, 403):
            log.error("audius.auth_rejected status=%s: check AUDIUS_API_KEY / AUDIUS_BEARER_TOKEN", res.status_code)
            raise HTTPException(503, "Phlio Stream can't reach Audius right now.")
        if res.status_code >= 500:
            last = f"HTTP {res.status_code}"
            continue
        try:
            body = res.json()
        except ValueError:
            last = "bad JSON"
            continue
        _responses.put(key, body, ttl)
        return body
    log.warning("audius.read_failed path=%s reason=%s", path, last)
    raise HTTPException(502, "Audius is not reachable right now.")


_art = _TTLCache(300)
_ART_SIZES = ("480x480", "150x150", "1000x1000")


@router.get("/art/{track_id}")
async def art(track_id: str, request: Request, size: str = "480x480", c=Depends(get_container)):
    """A track's cover, served from Phlio.

    Audius artwork lives on content nodes whose hosts come and go (and some
    networks block them), so the app loads covers from here: the first
    working copy among the track's artwork URLs and their mirrors, cached.
    Public like ``/stream`` (image loaders can't send the session token).
    """
    if not _TRACK_ID.fullmatch(track_id) or size not in _ART_SIZES:
        raise HTTPException(404, "Unknown track.")
    key = f"{track_id}:{size}"
    hit = _art.get(key)
    if hit is None:
        await c.cache.rate_limit(client_ip(request) or "?", "audius-art", 600)
        data = (await audius_get(c.settings, f"tracks/{track_id}")).get("data")
        artwork = data.get("artwork") if isinstance(data, dict) else None
        if not isinstance(artwork, dict):
            raise HTTPException(404, "No cover for this track.")
        urls = [artwork.get(s) for s in (size, *_ART_SIZES)]
        urls = [u for u in dict.fromkeys(urls) if isinstance(u, str) and u.startswith("https://")]
        mirrors = [m.rstrip("/") for m in artwork.get("mirrors") or [] if isinstance(m, str) and m.startswith("https://")]
        for u in list(urls):
            path = "/" + u.split("://", 1)[1].split("/", 1)[-1]
            urls += [m + path for m in mirrors if not u.startswith(m)]
        for url in urls[:8]:
            try:
                res = await _client().get(url, follow_redirects=True)
            except httpx.HTTPError:
                continue
            kind = res.headers.get("content-type", "")
            if res.status_code == 200 and kind.startswith("image/") and len(res.content) <= 4_000_000:
                hit = (res.content, kind)
                _art.put(key, hit, 86_400)
                break
        if hit is None:
            log.warning("audius.art_failed track=%s", track_id)
            raise HTTPException(404, "Cover unavailable.")
    return Response(hit[0], media_type=hit[1], headers={"Cache-Control": "public, max-age=604800"})


def _count(value: Any) -> int | None:
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def _text(value: Any, limit: int = 2000) -> str | None:
    return value.strip()[:limit] if isinstance(value, str) and value.strip() else None


@router.get("/details/{track_id}")
async def details(track_id: str, user=Depends(get_current_user), c=Depends(get_container)):
    """Everything Phlio knows about one Audius track, from open sources.

    Audius (catalogue, stats, artist), LRCLIB (synced and plain lyrics) and
    MusicBrainz (release, label, ISRC, tags). Lyrics and MusicBrainz are
    looked up in parallel with short timeouts; if either is down the rest is
    still returned.
    """
    from app.domains.stream.lyrics import lyrics_record
    from app.domains.stream.musicbrainz import recording_for

    if not _TRACK_ID.fullmatch(track_id):
        raise HTTPException(404, "Unknown track.")
    from app.domains.kids import policy as policy_kids
    kid = policy_kids.is_kid(user)
    await c.cache.rate_limit(user.id, "audius-details", 60)
    t = (await audius_get(c.settings, f"tracks/{track_id}")).get("data")
    if not isinstance(t, dict):
        raise HTTPException(404, "Not found on Audius.")
    u = t.get("user") if isinstance(t.get("user"), dict) else {}
    title = _text(t.get("title"), 200) or "Untitled"
    artist = _text(u.get("name"), 200) or _text(u.get("handle"), 200) or ""
    duration = _count(t.get("duration"))
    lyrics, recording = await asyncio.gather(
        lyrics_record(c.settings.lrclib_url, title, artist, duration),
        recording_for(title, artist, duration),
        return_exceptions=True)
    tags = [x.strip() for x in str(t.get("tags") or "").split(",") if x.strip()][:12]
    pic = u.get("profile_picture") if isinstance(u.get("profile_picture"), dict) else {}
    permalink = _text(t.get("permalink"), 300)
    return JSONResponse({
        "id": f"audius_{track_id}",
        "title": title,
        "artist": {
            "id": _text(u.get("id"), 40),
            "name": artist,
            "handle": _text(u.get("handle"), 60),
            "verified": u.get("is_verified") is True,
            "followers": _count(u.get("follower_count")),
            "tracks": _count(u.get("track_count")),
            "location": _text(u.get("location"), 120),
            "bio": _text(u.get("bio"), 600),
            "picture": next((pic[k] for k in ("480x480", "150x150", "1000x1000")
                             if isinstance(pic.get(k), str) and pic[k].startswith("https://")), None),
        },
        "genre": _text(t.get("genre"), 60),
        "mood": _text(t.get("mood"), 60),
        "tags": tags,
        "description": _text(t.get("description")),
        "release_date": _text(t.get("release_date"), 40),
        "duration": duration,
        "bpm": t.get("bpm") if isinstance(t.get("bpm"), (int, float)) and not isinstance(t.get("bpm"), bool) else None,
        "key": _text(t.get("musical_key"), 20),
        "isrc": _text(t.get("isrc"), 20),
        "license": _text(t.get("license"), 120),
        "stats": {k: _count(t.get(f"{k}_count")) for k in ("play", "favorite", "repost", "comment")},
        "art_url": f"{c.settings.api_v1_prefix}/music/audius/art/{track_id}" if t.get("artwork") else None,
        "stream_url": f"{c.settings.api_v1_prefix}/music/audius/stream/{track_id}",
        "audius_url": f"https://audius.co{permalink}" if permalink and permalink.startswith("/") else None,
        "lyrics": lyrics if isinstance(lyrics, dict) and (not kid or policy_kids.kid_safe_text(
            lyrics.get("plain"), lyrics.get("synced"))) else None,
        "recording": recording if isinstance(recording, dict) else None,
        "sources": ["Audius", "LRCLIB", "MusicBrainz"],
    }, headers={"Cache-Control": "private, max-age=300"})


@router.get("/{path:path}")
async def read(path: str, request: Request, user=Depends(get_current_user), c=Depends(get_container)):
    """A cached, allowlisted Audius catalogue read."""
    path = path.strip("/")
    ttl = next((ttl for pattern, ttl in _ALLOWED if pattern.fullmatch(path)), None)
    if ttl is None:
        raise HTTPException(404, "Not found.")
    params = {k: v for k, v in request.query_params.items() if k in _PARAMS}
    key = path + "?" + "&".join(f"{k}={v[:200]}" for k, v in sorted(params.items()))
    body, state = _responses.get(key), "hit"
    if body is None:
        await c.cache.rate_limit(user.id, "audius", 120)
        body, state = await audius_get(c.settings, path, params, ttl), "miss"
    from app.domains.kids import policy as kids
    if kids.is_kid(user) and isinstance(body, dict) and isinstance(body.get("data"), list):
        # Kids mode: tracks, playlists and artists that pass the strict check.
        body = dict(body, data=[x for x in body["data"] if not isinstance(x, dict) or kids.kid_safe_audius(x)])
    return JSONResponse(body, headers={"X-Phlio-Cache": state, "Cache-Control": "private, max-age=60"})
