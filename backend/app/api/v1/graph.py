"""Product APIs for the shared graph; no raw query language crosses this boundary."""

import math
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import AwareDatetime, BaseModel, Field

from app.api.deps import get_agent_tools, get_container, get_current_user
from app.core.container import Container
from app.domains.graph.service import key
from app.domains.graph.store import now
from app.domains.identity.entities import User

router = APIRouter(tags=["social graph"])


class RelationshipIn(BaseModel):
    target_user_id: str = Field(min_length=1, max_length=100)


class ObjectIn(BaseModel):
    object_type: str
    domain_ref: str = Field(min_length=1, max_length=150)


class ActionIn(BaseModel):
    action: str = Field(min_length=1, max_length=30)


class PolicyIn(BaseModel):
    platform: str = "*"
    object_type: str = "*"
    verb: str = "*"
    audience: Literal[
        "nobody", "selected_users", "close_friends", "friends", "followers", "room_members", "public"
    ] = "nobody"
    identity_mode: Literal["identified", "anonymous", "hidden"] = "hidden"
    foxy_access: Literal["none", "personal", "group", "both"] = "none"
    selected_users: list[str] = Field(default_factory=list, max_length=100)
    expires_at: AwareDatetime | None = None


class NoteIn(BaseModel):
    music_id: str | None = Field(default=None, pattern=r"^(?:[A-Za-z0-9]{22}|audius_[A-Za-z0-9]{1,32})$")
    object_id: str | None = None
    recipients: list[str] = Field(default_factory=list, max_length=50)
    room_id: str | None = None
    text: str = Field(min_length=1, max_length=4000)
    expires_at: AwareDatetime | None = None


class ContextIn(BaseModel):
    participants: list[str] = Field(default_factory=list, max_length=20)
    platform: str
    purpose: Literal["personal", "group"]
    verbs: list[str] = Field(default_factory=lambda: ["liked", "saved", "watched"], max_length=10)


@router.post("/social/friendships", status_code=201)
async def request_friend(
    body: RelationshipIn, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    return await c.graph.relationship(user.id, body.target_user_id, "request")


@router.post("/social/friendships/{target}/{action}")
async def change_friend(
    target: str,
    action: Literal["accept", "decline", "remove"],
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    return await c.graph.relationship(user.id, target, action)


@router.put("/social/blocks/{target}")
async def block(target: str, user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    return await c.graph.relationship(user.id, target, "block")


@router.delete("/social/blocks/{target}")
async def unblock(target: str, user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    return await c.graph.relationship(user.id, target, "unblock")


@router.get("/social/connections")
async def connections(user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    return await c.graph.connections(user.id)


@router.post("/objects", status_code=201)
async def register_object(
    body: ObjectIn, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    # Objects wrap real domain records. Clients cannot invent bookings, payments, or other people's posts.
    if body.object_type == "social.post":
        post = await c.social_repository.get_post(body.domain_ref)
        if not post or post.author_id != user.id:
            raise HTTPException(403, "Choose a post you own.")
        return await c.graph.register_object(user.id, body.object_type, body.domain_ref, post.text[:160])
    if body.object_type == "rooms.room":
        room = await c.rooms_repository.get_room(body.domain_ref)
        if not room or room.created_by != user.id:
            raise HTTPException(403, "Choose a room you own.")
        return await c.graph.register_object(
            user.id,
            body.object_type,
            body.domain_ref,
            room.name,
            audience="room" if room.is_private else "public",
            room_id=room.id,
        )
    raise HTTPException(400, "This object type is registered by its domain workflow.")


@router.get("/objects/{object_id}")
async def get_object(
    object_id: str, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    return await c.graph.object_for(user.id, object_id)


@router.post("/objects/{object_id}/actions")
async def action(
    object_id: str,
    body: ActionIn,
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    return await c.graph.action(user.id, object_id, body.action)


@router.get("/objects/{object_id}/social-context")
async def social_context(
    object_id: str, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    return await c.graph.social_context(user.id, object_id)


@router.put("/privacy/activity")
async def policy(
    body: PolicyIn, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    return await c.graph.set_policy(user.id, body.model_dump(mode="json"))


@router.get("/privacy/activity")
async def policies(user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    return await c.graph.store.rows("privacy_policy", {"owner": user.id})


@router.get("/activity/friends")
async def activity_feed(
    platform: str | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=100),
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    return await c.graph.activity_feed(user.id, platform, cursor, limit)


@router.post("/notes", status_code=201)
async def note(body: NoteIn, user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    from app.api.v1.music import prepare_selection
    music = await prepare_selection(c,user.id,'note',body.music_id)
    note = await c.graph.create_note(user.id, **body.model_dump(mode="json",exclude={'music_id'}))
    if music:
        note = await c.graph.store.put(note['id'],dict(note,music=music))
    return note


@router.get("/notes")
async def notes(
    object_id: str | None = None,
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    return {"items": await c.graph.notes(user.id, object_id)}


@router.post("/agent/context")
async def context(body: ContextIn, tools=Depends(get_agent_tools)):
    return await tools.get_shared_object_preferences(**body.model_dump())


@router.get("/social/creators")
async def creators(user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    candidates = await c.identity_repository.search_users("", 100)
    return {
        "items": [
            dict(c.graph.profile(candidate), is_creator=candidate.is_creator)
            for candidate in candidates
            if candidate.is_creator and not await c.graph.blocked(user.id, candidate.id)
        ]
    }


@router.get("/social/graph-status")
async def graph_status(user: User = Depends(get_current_user), c: Container = Depends(get_container)):
    if c.settings.app_env not in {"development", "testing"}:
        raise HTTPException(404, "Not found.")
    return {
        "database": c.settings.database_backend,
        "revision": await c.graph.store.revision(),
        "cache": dict(c.cache.stats),
        "privacy": dict(c.graph.metrics),
    }


class LifecycleIn(BaseModel):
    state: Literal["active", "tombstone"]


@router.patch("/objects/{object_id}")
async def lifecycle(
    object_id: str,
    body: LifecycleIn,
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    obj = await c.graph.store.get(object_id) if object_id.startswith("phlio_object:") else None
    if not obj or obj["owner"] != user.id:
        raise HTTPException(404, "Object unavailable.")
    obj["state"] = body.state
    return await c.graph.store.put(object_id, obj)


class AliasIn(BaseModel):
    provider: str = Field(min_length=1, max_length=80)
    external_id: str = Field(min_length=1, max_length=200)


@router.put("/objects/{object_id}/aliases")
async def alias(
    object_id: str,
    body: AliasIn,
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    return await c.graph.bind_alias(user.id, object_id, body.provider, body.external_id)


@router.get("/objects/{object_id}/children")
async def children(
    object_id: str, user: User = Depends(get_current_user), c: Container = Depends(get_container)
):
    return {"items": await c.graph.related_objects(user.id, object_id)}


class ContactMatchIn(BaseModel):
    phones: list[str] = Field(max_length=300)
    region: str = Field(default="IN", pattern=r"^[A-Z]{2}$")


def contact_phone(value, region):
    import phonenumbers
    try:
        number = phonenumbers.parse(value[:64], region)
        if phonenumbers.is_possible_number(number):
            return phonenumbers.format_number(number, phonenumbers.PhoneNumberFormat.E164)
    except phonenumbers.NumberParseException:
        pass
    return None


@router.post("/social/contacts/match")
async def match_contacts(body: ContactMatchIn, user=Depends(get_current_user), c=Depends(get_container)):
    await c.cache.rate_limit(user.id, "contact_match", 30)
    matches = []
    seen = set()
    for raw in body.phones:
        phone = contact_phone(raw, body.region)
        if not phone or phone in seen:
            continue
        seen.add(phone)
        peer = await c.identity_repository.get_by_phone(phone)
        if peer and peer.id != user.id and not await c.graph.blocked(user.id, peer.id):
            matches.append(dict(c.graph.profile(peer), matched_phone=raw))
    return matches


@router.get("/social/find-friends")
async def find_friends(q: str = Query(default="", max_length=100),
                       user=Depends(get_current_user), c=Depends(get_container)):
    await c.cache.rate_limit(user.id, "friend_search", 60)
    if len(q.strip()) < 2:
        return []
    peers = await c.identity_repository.search_users(q.strip().lstrip("@"), 30)
    return [c.graph.profile(peer) for peer in peers
            if peer.id != user.id and not await c.graph.blocked(user.id, peer.id)]


# -- Discover people (Instagram's "Suggested for you") -------------------------


def _first(display):
    return (display or "").split(" ")[0] or display


@router.get("/social/suggestions")
async def suggestions(
    for_user: str | None = Query(default=None, max_length=100),
    limit: int = Query(default=20, ge=1, le=50),
    user: User = Depends(get_current_user),
    c: Container = Depends(get_container),
):
    """People to follow, best first.

    Without `for_user` (your own profile, "Discover people"): people followed
    by the people you follow (the more of them, the higher), people who
    follow you that you don't follow back, friends of friends, then popular
    accounts. With `for_user` (someone else's profile, "Suggested for you"):
    accounts like theirs — who they follow and who their followers follow —
    still ranked up by mutuals with you.
    Never suggests you, people you already follow, blocked accounts or
    anyone you dismissed.
    """
    me = user.id
    follows = await c.graph.store.rows("follows")
    out_of: dict[str, set[str]] = {}
    into: dict[str, set[str]] = {}
    for edge in follows:
        a, b = str(edge["in"]).removeprefix("user:"), str(edge["out"]).removeprefix("user:")
        out_of.setdefault(a, set()).add(b)
        into.setdefault(b, set()).add(a)
    friends: dict[str, set[str]] = {}
    for edge in await c.graph.store.rows("friend", {"status": "accepted"}):
        a, b = str(edge["in"]).removeprefix("user:"), str(edge["out"]).removeprefix("user:")
        friends.setdefault(a, set()).add(b)
        friends.setdefault(b, set()).add(a)
    blocked = {str(r["out"]).removeprefix("user:") for r in await c.graph.store.rows("block", {"in": "user:" + me})}
    blocked |= {str(r["in"]).removeprefix("user:") for r in await c.graph.store.rows("block", {"out": "user:" + me})}
    hidden = {r.get("target") for r in await c.graph.store.rows("suggestion_hidden", {"owner": me})}

    following = out_of.get(me, set())
    known = following | friends.get(me, set())
    score: dict[str, float] = {}
    via: dict[str, set[str]] = {}   # mutuals: people you know who follow them
    follows_you: set[str] = set()

    def add(uid, points):
        score[uid] = score.get(uid, 0) + points

    target = None
    if for_user:
        target = await c.graph.user(for_user)
        for uid in out_of.get(target.id, set()):
            add(uid, 3)
        for fan in into.get(target.id, set()):
            for uid in out_of.get(fan, set()):
                add(uid, 0.5)
    for person in known:
        for uid in out_of.get(person, set()) | friends.get(person, set()):
            add(uid, 2 if target else 3)
            if person in into.get(uid, set()) or uid in friends.get(person, set()):
                via.setdefault(uid, set()).add(person)
    for fan in into.get(me, set()):
        add(fan, 4)
        follows_you.add(fan)
    # Popular accounts keep the list full for brand-new users.
    for uid, fans in into.items():
        add(uid, math.log1p(len(fans)) * 0.6)

    exclude = {me} | following | blocked | hidden
    if target:
        exclude.add(target.id)
    ranked = sorted((uid for uid in score if uid not in exclude), key=lambda u: -score[u])

    people = {p.id: p for p in await c.identity_repository.get_many(ranked[: limit * 2])}
    mutual_ids = {m for uid in ranked[: limit * 2] for m in sorted(via.get(uid, set()))[:3]}
    mutual_people = {p.id: p for p in await c.identity_repository.get_many(list(mutual_ids))}
    items = []
    for uid in ranked:
        person = people.get(uid)
        if person is None:
            continue
        mutuals = [mutual_people[m] for m in sorted(via.get(uid, set())) if m in mutual_people][:3]
        count = len(via.get(uid, set()))
        if uid in follows_you:
            reason = "Follows you"
        elif count == 1 and mutuals:
            reason = f"Followed by {mutuals[0].username}"
        elif count > 1 and mutuals:
            reason = f"Followed by {mutuals[0].username} + {count - 1} more"
        elif target and uid in out_of.get(target.id, set()):
            reason = f"Followed by {target.username}"
        else:
            reason = "Popular on Phlio" if len(into.get(uid, set())) >= 5 else "Suggested for you"
        items.append(dict(c.graph.profile(person), bio=getattr(person, "bio", "") or "",
                          is_creator=getattr(person, "is_creator", False),
                          reason=reason, mutual_count=count,
                          mutuals=[c.graph.profile(m) for m in mutuals],
                          followers_count=len(into.get(uid, set()))))
        if len(items) >= limit:
            break
    return {"items": items}


@router.post("/social/suggestions/{target}/dismiss", status_code=204)
async def dismiss_suggestion(target: str, user: User = Depends(get_current_user),
                             c: Container = Depends(get_container)):
    """The ✕ on a suggestion card: don't suggest this person again."""
    peer = await c.graph.user(target)
    await c.graph.store.put(key("suggestion_hidden", user.id, peer.id),
                            dict(owner=user.id, target=peer.id, created_at=now()))
