"""Top-level API router. `app/main.py` mounts this once under `settings.api_v1_prefix`."""

from __future__ import annotations

from fastapi import APIRouter

from app.api.v1 import (
    activity,
    agent,
    auth,
    book,
    creator_chat,
    graph,
    content,
    home,
    messaging,
    pay,
    rooms,
    shop,
    social,
    social_videos,
    stickers,
    users,
)

api_router = APIRouter()
api_router.include_router(auth.router)
from app.api.v1 import auth_security
api_router.include_router(auth_security.router)
api_router.include_router(users.router)
api_router.include_router(home.router)
# Moments before social: /social/moments/* must not hit social's catch-alls.
from app.api.v1 import moments
api_router.include_router(moments.router)
# Avatars (/social/avatar), before social's catch-alls.
from app.api.v1 import avatars
api_router.include_router(avatars.router)
# Smart filters (/social/filters), before social's catch-alls.
from app.api.v1 import smart_filters
api_router.include_router(smart_filters.router)
# Snap friend lists, also before social's catch-alls.
from app.api.v1 import snap_lists
api_router.include_router(snap_lists.router)
# Notes (Instagram-style status bubbles), before social's catch-alls.
from app.api.v1 import status_notes

api_router.include_router(status_notes.router)
api_router.include_router(social.router)
api_router.include_router(social_videos.router)
api_router.include_router(rooms.router)
api_router.include_router(shop.router)
api_router.include_router(agent.router)
api_router.include_router(book.router)
api_router.include_router(pay.router)
api_router.include_router(activity.router)
from app.api.v1 import notifications  # noqa: E402
api_router.include_router(notifications.router)
api_router.include_router(stickers.router)

api_router.include_router(messaging.router)

api_router.include_router(creator_chat.router)

api_router.include_router(graph.router)

api_router.include_router(content.router)

from app.api.v1 import news
api_router.include_router(news.router)

from app.api.v1 import social_comments
api_router.include_router(social_comments.router)

from app.api.v1 import realtime
api_router.include_router(realtime.router)
from app.api.v1 import playlists
api_router.include_router(playlists.router)
from app.api.v1 import anime
api_router.include_router(anime.router)
from app.api.v1 import similar
api_router.include_router(similar.router)
from app.api.v1 import audius, music
# Audius first: its /music/audius/* routes must win over music.py's routes.
api_router.include_router(audius.router)
api_router.include_router(music.router)

from app.api.v1 import pay_gateway
api_router.include_router(pay_gateway.router)

from app.api.v1 import appearance
api_router.include_router(appearance.router)
from app.api.v1 import dashboard
api_router.include_router(dashboard.router)
from app.api.v1 import explore_places
api_router.include_router(explore_places.router)
from app.api.v1 import blends, watch_party
api_router.include_router(blends.router)
api_router.include_router(watch_party.router)
# Seasonal festival / event banners (public).
from app.api.v1 import events
api_router.include_router(events.router)
# Parcel tracking in Phlio Shop (AfterShip).
from app.api.v1 import shop_tracking
api_router.include_router(shop_tracking.router)
# Place names (Google Maps Platform, server-side key).
from app.api.v1 import places
api_router.include_router(places.router)
# Community fact checks (Community Notes-style).
from app.api.v1 import fact_checks
api_router.include_router(fact_checks.router)
# Creator memberships (members-only videos, Razorpay test checkout).
from app.api.v1 import memberships
api_router.include_router(memberships.router)

from app.api.v1 import timeline
api_router.include_router(timeline.router)
from app.api.v1 import activities
api_router.include_router(activities.router)
from app.api.v1 import fitness
api_router.include_router(fitness.router)
# Admin panel: admin accounts, cross-platform analytics, live stream, integrations.
from app.api.v1 import admin
api_router.include_router(admin.router)
# Phlio Pay profile: QR codes, test bank accounts and cards, pay settings.
from app.api.v1 import pay_profile
api_router.include_router(pay_profile.router)
from app.api.v1 import profile_actions
api_router.include_router(profile_actions.router)
# Voice typing in every text field, and Edit with AI (Step1X-Edit) for photos.
from app.api.v1 import voice, ai_image
api_router.include_router(voice.router)
api_router.include_router(ai_image.router)
# Kids mode (under 13): status, birthday, parent PIN, "Made for kids".
from app.api.v1 import kids
api_router.include_router(kids.router)
