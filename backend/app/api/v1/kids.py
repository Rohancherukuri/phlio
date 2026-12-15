"""Kids mode: status, birthday, parent PIN and approvals, "Made for kids".

    GET  /kids/status                  {kids_mode, age, needs_birthday, parent_pin_set, allowed}
    POST /kids/birthday                {date_of_birth}: once, for accounts without one
    PUT  /kids/parent/pin              {pin, current_pin?}: a parent sets (or changes) the PIN
    POST /kids/parent/approve          {pin, purpose}: a short-lived approval token
    PUT  /kids/made-for-kids           {path, made_for_kids}: creators mark a post or video
    POST /kids/check-text              {text}: whether a text is OK for kids (for live hints)

Rules live in ``app/domains/kids/policy.py``; the locked areas are enforced
by ``app/middleware/kids_guard.py``.
"""

from __future__ import annotations

import base64
import datetime as dt
import hashlib
import hmac
import os
import time

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from app.api.deps import get_container, get_current_user
from app.domains.graph.service import key
from app.domains.graph.store import now
from app.domains.kids import policy

router = APIRouter(prefix="/kids", tags=["kids"])

APPROVAL_SECONDS = 10 * 60
ALLOWED = ["social", "stream", "shop"]


def _pin_key(uid: str) -> str:
    return key("kids_parent", uid)


def _hash(pin: str, salt: bytes) -> str:
    return hashlib.pbkdf2_hmac("sha256", pin.encode(), salt, 200_000).hex()


def approval_token(settings, uid: str, purpose: str = "shop") -> str:
    exp = int(time.time()) + APPROVAL_SECONDS
    body = f"{uid}:{purpose}:{exp}"
    sig = hmac.new(settings.jwt_secret.encode(), body.encode(), hashlib.sha256).hexdigest()
    return base64.urlsafe_b64encode(f"{purpose}:{exp}:{sig}".encode()).decode()


def approval_ok(settings, uid: str, token: str, purpose: str = "shop") -> bool:
    try:
        got_purpose, exp, sig = base64.urlsafe_b64decode(token.encode()).decode().split(":")
        if got_purpose != purpose or int(exp) < time.time():
            return False
    except (ValueError, UnicodeDecodeError):
        return False
    expected = hmac.new(settings.jwt_secret.encode(), f"{uid}:{purpose}:{exp}".encode(), hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, sig)


@router.get("/status")
async def status(user=Depends(get_current_user), c=Depends(get_container)):
    age = policy.age_of(user)
    kid = policy.is_kid(user)
    row = await c.graph.store.get(_pin_key(user.id)) or {}
    return {
        "kids_mode": kid,
        "age": age,
        "needs_birthday": user.date_of_birth is None,
        "parent_pin_set": bool(row.get("hash")),
        "allowed": ALLOWED if kid else None,
        "kids_age": policy.KIDS_AGE,
    }


class BirthdayIn(BaseModel):
    date_of_birth: dt.date


@router.post("/birthday")
async def set_birthday(body: BirthdayIn, user=Depends(get_current_user), c=Depends(get_container)):
    """Sets the date of birth once. Changing it later goes through support,
    so kids mode can't be switched off by editing a birthday."""
    if user.date_of_birth is not None:
        raise HTTPException(409, "Your birthday is already set. Contact Phlio support to change it.")
    today = dt.datetime.now(dt.UTC).date()
    if not dt.date(1900, 1, 1) <= body.date_of_birth < today or policy.age_on(body.date_of_birth, today) < 3:
        raise HTTPException(422, "Choose your real date of birth.")
    user.date_of_birth = body.date_of_birth
    await c.identity_repository.update_user(user)
    from app.middleware.kids_guard import forget
    forget(user.id)
    return await status(user, c)


class PinIn(BaseModel):
    pin: str = Field(pattern=r"^\d{4,6}$")
    current_pin: str | None = Field(default=None, pattern=r"^\d{4,6}$")


async def _check_pin(c, uid: str, pin: str | None) -> bool:
    row = await c.graph.store.get(_pin_key(uid)) or {}
    if not row.get("hash") or not pin:
        return False
    return hmac.compare_digest(row["hash"], _hash(pin, bytes.fromhex(row["salt"])))


@router.put("/parent/pin")
async def set_pin(body: PinIn, user=Depends(get_current_user), c=Depends(get_container)):
    await c.cache.rate_limit(user.id, "kids_pin", 5)
    row = await c.graph.store.get(_pin_key(user.id)) or {}
    if row.get("hash") and not await _check_pin(c, user.id, body.current_pin):
        raise HTTPException(403, "Enter the current parent PIN to change it.")
    salt = os.urandom(16)
    await c.graph.store.put(_pin_key(user.id), dict(owner=user.id, salt=salt.hex(), hash=_hash(body.pin, salt),
                                                     updated_at=now()))
    return {"parent_pin_set": True}


class ApproveIn(BaseModel):
    pin: str = Field(pattern=r"^\d{4,6}$")
    purpose: str = Field(default="shop", pattern=r"^(shop)$")


@router.post("/parent/approve")
async def approve(body: ApproveIn, user=Depends(get_current_user), c=Depends(get_container)):
    """A parent enters their PIN; the app gets a 10-minute approval token."""
    await c.cache.rate_limit(user.id, "kids_pin", 5)
    row = await c.graph.store.get(_pin_key(user.id)) or {}
    if not row.get("hash"):
        raise HTTPException(409, "A parent needs to set a parent PIN first (Profile → Kids mode).")
    if not await _check_pin(c, user.id, body.pin):
        raise HTTPException(403, "That PIN isn't right.")
    return {"token": approval_token(c.settings, user.id, body.purpose), "expires_in": APPROVAL_SECONDS}


class MadeForKidsIn(BaseModel):
    path: str = Field(pattern=r"^social/[A-Za-z0-9:_\-]{1,80}$")
    made_for_kids: bool


async def made_for_kids_ids(c, post_ids: list[str] = (), video_ids: list[str] = ()) -> set[str]:
    """Which of these posts / videos their creators marked "Made for kids"."""
    from app.api.v1.social import post_settings

    marked = {pid for pid, row in (await post_settings(c, list(post_ids))).items() if row.get("made_for_kids")}
    if video_ids:
        rows = await c.graph.store.get_many([key("platform_content", "social", v) for v in video_ids])
        marked |= {r["domain_ref"] for r in rows if r.get("made_for_kids") and r.get("domain_ref")}
    return marked


@router.put("/made-for-kids")
async def mark(body: MadeForKidsIn, user=Depends(get_current_user), c=Depends(get_container)):
    """Creators mark their post or video as made for kids (shown in kids mode,
    with strict comments)."""
    from app.api.v1.social import owned_social_content, post_setting_key

    ref = body.path.split("/", 1)[1]
    obj = await owned_social_content(ref, user, c)
    if obj["object_type"] == "social.post":
        row = await c.graph.store.get(post_setting_key(ref)) or dict(post_id=ref, author=user.id, profile_only=False,
                                                                       pinned_at=None)
        row = {k: v for k, v in row.items() if k != "id"}
        row["made_for_kids"] = body.made_for_kids
        await c.graph.store.put(post_setting_key(ref), row)
    else:
        details_key = key("platform_content", "social", ref)
        row = {k: v for k, v in (await c.graph.store.get(details_key) or {}).items() if k != "id"}
        row.update(platform="social", domain_ref=ref, made_for_kids=body.made_for_kids)
        await c.graph.store.put(details_key, row)
    return {"path": body.path, "made_for_kids": body.made_for_kids}


class TextIn(BaseModel):
    text: str = Field(max_length=4000)


@router.post("/check-text")
async def check_text(body: TextIn, user=Depends(get_current_user)):
    found = policy.problems(body.text)
    return {"ok": not found, "problems": found}


def comment_problem(text: str) -> str | None:
    """The message to show when a comment isn't OK for kids, else None."""
    found = policy.problems(text)
    if not found:
        return None
    if "contact" in found:
        return "To keep everyone safe, comments here can't include contact details, links or meet-up plans."
    return "Let's keep it kind. That comment has words that aren't allowed here."


def _shop_category(value) -> str:
    return str(value or "").strip().lower().replace(" & ", "_and_").replace(" ", "_")


async def kid_visible(c, item: dict) -> bool:
    """Whether a kid may see a content item (a /content presentation dict)."""
    platform = item.get("platform")
    if platform == "stream":
        return policy.kid_safe_stream(item)
    if platform == "shop":
        return (_shop_category(item.get("category")) in policy.KID_SHOP_CATEGORIES
                and policy.kid_safe_text(item.get("title"), item.get("description")))
    if platform == "social":
        ref = str(item.get("ref") or "")
        return (ref in await made_for_kids_ids(c, [ref], [ref])
                and policy.kid_safe_text(item.get("title"), item.get("description")))
    return False


async def strict_comments_for(c, obj: dict) -> bool:
    """Comments on made-for-kids content are checked strictly for everyone."""
    ref = str(obj.get("domain_ref") or "")
    return obj.get("platform") == "social" and ref in await made_for_kids_ids(c, [ref], [ref])
