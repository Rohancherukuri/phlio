"""
Phlio avatars: a customisable low-poly 3D character (like Bitmoji) that
people build in the app and use as a sticker in Moments, snaps and chats.

The app builds and renders the 3D avatar from this small config (its own
low-poly renderer plus stage and toon-outline shaders), so storing it is
cheap and it can be re-rendered at any size, angle or pose.

``GET /api/v1/social/avatar``             mine (null until created)
``PUT /api/v1/social/avatar``             save mine
``DELETE /api/v1/social/avatar``
``GET /api/v1/social/avatar/u/{username}`` someone's (if they made one)
"""

from __future__ import annotations

import datetime as dt
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from app.api.deps import get_container, get_current_user
from app.domains.graph.service import key

router = APIRouter(prefix="/social/avatar", tags=["social"])
HEX = r"^#[0-9A-Fa-f]{6}$"


class AvatarConfig(BaseModel):
    """The look of a Phlio avatar (rendered in the app). ``kit`` picks the
    renderer: 3 = HD avatars (``hd_*``), 2 = the modular chibi kit (``k_*``)."""

    skin: str = Field(default="#E0A47A", pattern=HEX)
    face: Literal["oval", "round", "square", "heart", "long", "angular", "soft"] = "oval"
    hair: Literal["none", "buzz", "short", "swept", "spiky", "quiff", "curly", "wavy", "long", "bun",
                  "ponytail", "afro", "mohawk", "side", "bob", "pigtails"] = "swept"
    hair_color: str = Field(default="#1E2230", pattern=HEX)
    eyes: Literal["round", "almond", "sleepy", "happy", "wink", "sharp", "wide", "cute"] = "round"
    eye_color: str = Field(default="#3B2416", pattern=HEX)
    brows: Literal["soft", "straight", "arched", "bold", "angry", "raised"] = "soft"
    mouth: Literal["smile", "grin", "open", "smirk", "neutral", "frown", "tongue", "cool"] = "smile"
    beard: Literal["none", "stubble", "short", "full", "goatee", "moustache", "van_dyke", "chinstrap"] = "none"
    glasses: Literal["none", "round", "square", "aviator", "sun", "round_tint", "visor"] = "none"
    top: Literal["tee", "hoodie", "shirt", "jacket", "kurta", "dress", "suit", "trench", "track"] = "suit"
    top_color: str = Field(default="#2F6FD6", pattern=HEX)
    accent_color: str = Field(default="#F08A2E", pattern=HEX)
    pants_color: str = Field(default="#2A3554", pattern=HEX)
    accessory: Literal["none", "earrings", "cap", "beanie", "headphones", "bindi", "nose_ring", "scarf", "cape", "crown"] = "none"
    background: Literal["studio", "gradient", "sunset", "mint", "night", "none"] = "studio"
    blush: bool = True
    freckles: bool = False
    # The modular 3D kit (app: avatar_kit.dart). Older apps ignore these.
    kit: int = 2
    k_head: Literal["round", "oval", "soft_square", "heart", "long"] = "oval"
    k_eyes: Literal["dot", "round", "happy", "sleepy", "wink", "almond", "big"] = "dot"
    k_brows: Literal["soft", "thin", "straight", "bushy", "determined", "raised"] = "soft"
    k_nose: Literal["button", "round", "pointed", "small", "wide"] = "button"
    k_mouth: Literal["grin", "smile", "laugh", "smirk", "neutral", "tongue", "o"] = "grin"
    k_hair: Literal["none", "spiky", "crop", "fringe", "bob", "long", "ponytail", "buns", "curly", "mohawk"] = "spiky"
    k_beard: Literal["none", "moustache", "goatee", "full", "chinstrap", "stubble"] = "none"
    k_top: Literal["tee", "hoodie", "shirt", "jacket", "sweater", "dress", "kurta"] = "tee"
    k_bottom: Literal["shorts", "trousers", "joggers", "skirt"] = "shorts"
    k_shoes: Literal["sneakers", "boots", "sandals"] = "sneakers"
    k_glasses: Literal["none", "round", "square", "sun", "aviator"] = "none"
    k_hat: Literal["none", "cap", "beanie", "bucket", "headphones", "crown"] = "none"
    k_earrings: Literal["none", "studs", "hoops"] = "none"
    shoe_color: str = Field(default="#F5F4F0", pattern=HEX)
    # HD avatars (app: avatar_hd.dart, kit 3): a base body plus parts.
    hd_base: Literal["female", "male"] = "female"
    hd_hair: Literal["none", "long", "bob", "bob_sleek", "ponytail", "braid", "afro",
                     "short_1", "short_2", "short_3", "short_4"] = "long"
    hd_eyes: Literal["brownlight", "brown", "green", "bluegreen", "blue", "lightblue", "deepblue",
                     "grey", "ice"] = "brownlight"
    hd_brows: Literal["b01", "b02", "b03", "b04", "b05", "b06", "b07", "b08", "b09", "b10", "b11", "b12"] = "b10"
    hd_top: Literal["oversized_tee", "hoodie", "bomber", "denim_jacket", "slip_dress", "fitted_tee", "tee",
                    "crew_tee", "long_sleeve", "tank", "crop_top", "blouse", "pinstripe", "layered",
                    "suit_jacket"] = "fitted_tee"
    hd_bottom: Literal["baggy_jeans", "wide_trousers", "cargo", "joggers", "pleated_skirt", "jeans", "shorts",
                       "skirt", "leggings", "trousers", "overalls"] = "jeans"
    hd_shoes: Literal["chunky_sneakers", "court_sneakers", "trainers", "oxford", "loafers", "derby"] = "trainers"
    hd_hat: Literal["none", "fedora", "trilby"] = "none"
    # Female-base only (makeup, earrings) and male-base only (facial hair);
    # the app ignores them on the other base.
    hd_makeup: Literal["none", "natural", "glam", "bold_lip", "smoky"] = "none"
    hd_earrings: Literal["none", "studs", "hoops", "drops"] = "none"
    hd_facial: Literal["none", "stubble", "short_beard", "full_beard", "moustache", "goatee"] = "none"
    hd_skin: str = Field(default="#EECBB4", pattern=HEX)
    hd_hair_color: str = Field(default="#2A1A12", pattern=HEX)
    hd_top_color: str = Field(default="#E7DFD1", pattern=HEX)
    hd_bottom_color: str = Field(default="#597896", pattern=HEX)
    hd_shoe_color: str = Field(default="#9A968E", pattern=HEX)
    hd_hat_color: str = Field(default="#928A89", pattern=HEX)
    hd_lip_color: str = Field(default="#B4505A", pattern=HEX)
    hd_metal_color: str = Field(default="#D8B46A", pattern=HEX)


def _now() -> str:
    return dt.datetime.now(dt.UTC).isoformat()


async def _get(c, user_id: str) -> dict | None:
    row = await c.graph.store.get(key("avatar_config", user_id))
    return row.get("config") if row else None


@router.get("")
async def mine(user=Depends(get_current_user), c=Depends(get_container)):
    return {"avatar": await _get(c, user.id)}


@router.put("")
async def save(body: AvatarConfig, user=Depends(get_current_user), c=Depends(get_container)):
    await c.cache.rate_limit(user.id, "avatar-save", 30)
    await c.graph.store.put(key("avatar_config", user.id),
                            dict(owner=user.id, config=body.model_dump(), updated_at=_now()))
    return {"avatar": body.model_dump()}


@router.delete("", status_code=204)
async def remove(user=Depends(get_current_user), c=Depends(get_container)):
    if await c.graph.store.get(key("avatar_config", user.id)):
        await c.graph.store.delete(key("avatar_config", user.id))


@router.get("/u/{username}")
async def theirs(username: str, user=Depends(get_current_user), c=Depends(get_container)):
    person = await c.identity_repository.get_by_username(username.lower())
    if person is None:
        raise HTTPException(404, "Not found.")
    if await c.graph.blocked(user.id, person.id):
        raise HTTPException(404, "Not found.")
    return {"avatar": await _get(c, person.id)}
