"""
Application configuration.

All runtime configuration is read from environment variables (optionally via
a local `.env` file, see `.env.example`) through a single `Settings` object,
following the twelve-factor principle of keeping config out of code. Nothing
in this module should ever hold a real secret — defaults here are safe-only
for local development and are meant to be overridden in every other
environment (see architecture doc section 33-34, "Development Environments"
/ "Configuration").
"""

from __future__ import annotations

from functools import lru_cache
from typing import Literal

from pydantic import AliasChoices, Field, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Strongly-typed application settings, validated once at startup."""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )

    # --- General ---------------------------------------------------------
    app_env: Literal["development", "testing", "staging", "production"] = "development"
    debug: bool = True
    app_name: str = "Phlio API"
    api_v1_prefix: str = "/api/v1"
    razorpay_key_id: str = Field(default='', repr=False)
    razorpay_key_secret: str = Field(default='', repr=False)
    pay_gateway_database: str = 'data/pay_gateway.sqlite3'
    giphy_api_key: str = Field(default="", repr=False)
    # Spotify OAuth configuration. Keep credentials out of Settings repr/logs.
    # A client ID alone does not enable account linking or music playback.
    spotify_client_id: str = Field(default="", repr=False)
    music_database: str = 'data/music.sqlite3'
    # Audius (Phlio Stream catalogue, app/api/v1/audius.py). Create a key at
    # https://api.audius.co/plans: the API key is public, the bearer token is
    # secret (server only). Both optional; without them requests are anonymous.
    audius_api_key: str = ""
    audius_bearer_token: str = Field(default="", repr=False)
    audius_app_name: str = "Phlio"
    audius_api_url: str = "https://api.audius.co/v1"
    audius_fallback_url: str = "https://discoveryprovider.audius.co/v1"
    # Lyrics for "similar songs" / lyrics search (app/domains/stream/lyrics.py).
    lrclib_url: str = "https://lrclib.net"
    # Anime listings (app/api/v1/anime.py). Env: ANILIST_ENDPOINT.
    anilist_endpoint: str = "https://graphql.anilist.co"

    @field_validator("audius_api_key", "audius_bearer_token", mode="before")
    @classmethod
    def _drop_placeholders(cls, value):
        """Treat template values ("...", "<your key>", "changeme") as not set,
        so a half-filled .env doesn't send a bogus credential (Audius would
        answer 401 instead of serving the request anonymously)."""
        text = str(value or "").strip().strip('"').strip("'")
        lowered = text.lower()
        if not text or set(text) <= {".", "…", "*", "x", "X", "-"} or lowered.startswith(("<", "your", "change", "todo")):
            return ""
        return text
    spotify_callback_url: str = Field(
        default="",
        validation_alias=AliasChoices("SPOTIFY_CALLBACK_URL", "SPOTIFY_REDIRECT_URI"),
    )

    # --- Persistence -------------------------------------------------------
    # "memory": zero-setup, seeded in-process repositories (default; used in
    #           local dev and in the test suite).
    # "surreal": production-shaped repositories backed by SurrealDB.
    database_backend: Literal["memory", "surreal"] = "memory"

    surreal_url: str = "ws://localhost:8001/rpc"
    # Development only: if SurrealDB can't be reached at startup, run on the
    # in-memory demo backend (with a loud warning) instead of exiting.
    dev_memory_fallback: bool = True
    surreal_namespace: str = "phlio"
    surreal_database: str = "phlio"
    surreal_user: str = "root"
    surreal_password: str = "root"

    redis_url: str = "redis://127.0.0.1:6379/0"
    news_ingestion_enabled: bool = False
    # NewsAPI.org headlines alongside the RSS feeds (app/domains/graph/newsapi.py).
    news_api_key: str = Field(default="", repr=False)
    news_api_country: str = "us"
    news_api_interval_minutes: int = 180
    # AfterShip parcel tracking for Phlio Shop (app/infrastructure/aftership.py).
    aftership_api_key: str = Field(default="", repr=False)
    aftership_api_endpoint: str = "https://api.aftership.com/tracking/2026-07"
    # Google Maps Platform key for place names (Geocoding API + Places API (New)).
    google_maps_api_key: str = Field(default="", repr=False)
    redis_enabled: bool = False
    redis_namespace: str = "development"

    # Room file uploads stream here (see app/infrastructure/media_storage.py)
    # and are served back under /media by StaticFiles in main.py.
    media_root: str = "media"

    # --- Object storage (optional; Cloudflare R2 or any S3-compatible bucket) ---
    # Set these on disk-less hosts (Render free): SQLite databases and DM
    # files are restored from / backed up to the bucket, new uploads are
    # pushed to it, and /media files that aren't on disk redirect to
    # media_public_url (the bucket's public URL, e.g. https://pub-….r2.dev).
    # See app/infrastructure/media_sync.py.
    object_store_endpoint: str = ""  # R2: https://<ACCOUNT_ID>.r2.cloudflarestorage.com
    object_store_bucket: str = ""
    object_store_access_key: str = Field(default="", repr=False)
    object_store_secret_key: str = Field(default="", repr=False)
    object_store_region: str = "auto"
    # A second, PRIVATE bucket for state (SQLite databases with DMs and
    # payments, DM attachments, snap photos). The media bucket is public
    # (MEDIA_PUBLIC_URL), and a public r2.dev bucket serves every object in it,
    # so state must not live there. Same endpoint and keys as the media bucket.
    object_store_state_bucket: str = ""
    media_public_url: str = ""
    # How /media files that live in the bucket reach phones: "proxy" streams
    # them through the API (works on every network; some mobile carriers
    # block *.r2.dev), "redirect" sends a 307 to media_public_url (lighter
    # on the API; use with a custom bucket domain).
    media_delivery: str = "proxy"
    # Push notifications through OneSignal (app/infrastructure/onesignal.py).
    # Both empty = push off; in-app notifications still work.
    onesignal_app_id: str = ""
    onesignal_rest_api_key: str = Field(default="", repr=False)
    # Public base URL for absolute image links in pushes (default:
    # RENDER_EXTERNAL_URL, then the request's own host is not known here).
    public_base_url: str = ""
    state_sync_interval: float = 60  # seconds between backups to the bucket
    # Free hosting sleeps after 15 idle minutes; see app/infrastructure/keep_awake.py.
    keep_awake: bool = False
    keep_awake_url: str = ""  # default: RENDER_EXTERNAL_URL (set by Render)
    keep_awake_interval: float = 600
    # Re-date the seeded demo community's moments hourly so they stay inside
    # their 24 hours on a deployed demo (app/domains/graph/demo_refresh.py).
    demo_content_refresh: bool = False

    social_video_database: str = 'data/social_videos.sqlite3'
    messaging_database: str = 'data/messages.sqlite3'
    livekit_url: str = ''
    livekit_api_url: str = ''
    livekit_api_key: str = ''
    livekit_api_secret: str = ''
    messaging_media_root: str = 'data/dm_files'
    calls_ice_servers: list[dict] = Field(
        default_factory=lambda: [{'urls': 'stun:stun.l.google.com:19302'}]
    )

    # --- Auth --------------------------------------------------------------
    jwt_secret: str = "dev-only-change-me-dev-only-change-me"
    # Sign in with Google / Apple: the OAuth client ids whose ID tokens we
    # accept (comma separated). Google: the web client id the app passes as
    # serverClientId (plus the iOS client id). Apple: the app's bundle id
    # (iOS) and the Services ID (Android / web).
    google_client_ids: str = ""
    apple_client_ids: str = ""
    # Also accepted (merged into the lists above), so the ids can be set
    # under the same names the app uses.
    google_server_client_id: str = ""
    google_ios_client_id: str = ""
    apple_ios_bundle_id: str = ""
    apple_service_id: str = ""
    # Android package, for the Sign in with Apple web-flow callback redirect.
    android_package_name: str = "com.example.phlio"
    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 30
    refresh_token_expire_days: int = 7

    # --- Phlio Agent ---------------------------------------------------------
    anthropic_api_key: str | None = None
    anthropic_model: str = "claude-sonnet-4-6"

    # --- Voice typing (dictation, see api/v1/voice.py) -------------------------
    # Local faster-whisper by default; set an OpenAI-compatible endpoint
    # (e.g. https://api.groq.com/openai/v1 + whisper-large-v3-turbo) to use it.
    dictation_api_url: str = ""
    dictation_api_key: str = Field(default="", repr=False)
    dictation_api_model: str = "whisper-large-v3-turbo"

    # --- Edit with AI (Step1X-Edit, see api/v1/ai_image.py) --------------------
    # "step1x" (your own server, tools/step1x_edit_server) or "fal" (fal.ai).
    image_edit_provider: str = ""
    step1x_edit_url: str = ""
    step1x_edit_token: str = Field(default="", repr=False)
    step1x_edit_steps: int = 28
    fal_key: str = Field(default="", repr=False)

    # --- Phlio Core engine (Rust) -------------------------------------------
    core_engine_binary_path: str = "../phlio_core/target/release/phlio-core"

    # --- Logging ---------------------------------------------------------------
    # "text": human-readable, single-line-per-record — best for a local
    #          terminal during development.
    # "json": one JSON object per line — best for a log aggregator
    #          (CloudWatch, Loki, Datadog...) in staging/production. See
    #          Phlio_Final_Product_Blueprint.md section 38, "Observability":
    #          "Use: structured logs; ... error tracking; ...".
    log_level: str = "INFO"
    log_format: Literal["text", "json"] = "text"

    # --- Admin panel ---------------------------------------------------------
    # The first admin signup becomes the owner. With ADMIN_SIGNUP_CODE set,
    # that first signup must also give the code; in production the code is
    # required, so a fresh deploy can't be claimed by whoever finds it first.
    # Later admins join with an invite from an owner or admin.
    admin_signup_code: str = ""
    admin_token_hours: int = 8

    # --- CORS ----------------------------------------------------------------
    cors_allow_origins: str = "http://localhost:3000"

    # --- Hardening (see app/middleware/security.py) ---------------------------
    # JSON/form bodies above this are rejected with 413 (uploads are exempt).
    max_json_body_bytes: int = 4 * 1024 * 1024
    # Swagger UI / ReDoc / openapi.json. Unset = on everywhere except
    # production; set API_DOCS_ENABLED=true to expose them in production.
    api_docs_enabled: bool | None = None

    @property
    def cors_origins_list(self) -> list[str]:
        return [origin.strip() for origin in self.cors_allow_origins.split(",") if origin.strip()]

    @property
    def is_production(self) -> bool:
        return self.app_env == "production"

    @property
    def docs_enabled(self) -> bool:
        return self.api_docs_enabled if self.api_docs_enabled is not None else not self.is_production

    @model_validator(mode="after")
    def _refuse_insecure_production(self) -> "Settings":
        """Fail fast instead of serving production with a guessable JWT key.

        Anyone who knows the signing secret can mint access tokens for any
        account, so the development default (which is public in this repo)
        or a short secret must never reach production. Render's blueprint
        generates a random JWT_SECRET, so deployments there pass this check.
        """
        if self.is_production:
            if self.jwt_secret == "dev-only-change-me-dev-only-change-me" or len(self.jwt_secret) < 32:
                raise ValueError(
                    "JWT_SECRET must be set to a random value of at least 32 characters in "
                    "production (e.g. `python -c \"import secrets; print(secrets.token_urlsafe(48))\"`)."
                )
            if self.debug:
                # DEBUG would expose stack traces; production always runs without it.
                object.__setattr__(self, "debug", False)
        return self


@lru_cache
def get_settings() -> Settings:
    """Returns a cached, process-wide Settings instance.

    Cached with `lru_cache` so environment parsing happens exactly once per
    process, and so FastAPI's dependency system can cheaply request it
    anywhere via `Depends(get_settings)`.
    """
    return Settings()
