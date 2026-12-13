"""Edit with AI: prompt-based photo editing with Step1X-Edit (StepFun, Apache-2.0).

Long-press a photo in a DM or a Room, describe the change ("make it golden
hour", "remove the people in the back") and Phlio returns the edited photo.
The app keeps every version so you can go back, then save, send or export.

Step1X-Edit needs a large GPU (about 18 GB with FP8 + offload, 40+ GB at
full precision), so Phlio talks to it over HTTP:
* ``step1x``: your own Step1X-Edit server (``tools/step1x_edit_server``),
  set STEP1X_EDIT_URL (and STEP1X_EDIT_TOKEN if the server wants one);
* ``fal``: the hosted Step1X-Edit on fal.ai (``fal-ai/step1x-edit``, pay per
  use), set FAL_KEY.
IMAGE_EDIT_PROVIDER picks one; left empty, the first configured is used.
"""

from __future__ import annotations

import base64
import io
import logging

import httpx
from fastapi import APIRouter, Depends, File, Form, HTTPException, Response, UploadFile
from fastapi.concurrency import run_in_threadpool

from app.api.deps import get_container, get_current_user

log = logging.getLogger("phlio.ai_image")
router = APIRouter(prefix="/ai", tags=["ai"])

MAX_BYTES = 15 * 1024 * 1024
MAX_SIDE = 1024  # Step1X-Edit's native size level
FAL_URL = "https://fal.run/fal-ai/step1x-edit"


def provider(settings) -> str | None:
    """The configured Step1X-Edit backend, or None."""
    choice = (settings.image_edit_provider or "").strip().lower()
    ready = {"step1x": bool(settings.step1x_edit_url), "fal": bool(settings.fal_key)}
    if choice:
        return choice if ready.get(choice) else None
    return next((name for name, ok in ready.items() if ok), None)


@router.get("/image-edit/status")
async def status(user=Depends(get_current_user), c=Depends(get_container)):
    name = provider(c.settings)
    return {"enabled": name is not None, "provider": name, "model": "Step1X-Edit"}


def prepare(data: bytes) -> tuple[bytes, int, int]:
    """Checks the upload is a real image; returns a JPEG of at most 1024 px."""
    from PIL import Image, ImageOps, UnidentifiedImageError

    try:
        with Image.open(io.BytesIO(data)) as probe:
            probe.verify()
        img = Image.open(io.BytesIO(data))
        img = ImageOps.exif_transpose(img).convert("RGB")
    except (UnidentifiedImageError, OSError, ValueError) as exc:
        raise HTTPException(422, "That file isn't a photo Phlio can edit.") from exc
    if min(img.size) < 32:
        raise HTTPException(422, "That photo is too small to edit.")
    img.thumbnail((MAX_SIDE, MAX_SIDE))
    out = io.BytesIO()
    img.save(out, "JPEG", quality=94)
    return out.getvalue(), img.width, img.height


def _kind(data: bytes) -> str:
    return "image/png" if data[:8] == b"\x89PNG\r\n\x1a\n" else "image/webp" if data[8:12] == b"WEBP" else "image/jpeg"


async def _fal(settings, image: bytes, prompt: str, seed: int | None) -> bytes:
    payload = {
        "prompt": prompt,
        "image_url": "data:image/jpeg;base64," + base64.b64encode(image).decode(),
        "num_inference_steps": settings.step1x_edit_steps,
        "guidance_scale": 6,
        "output_format": "jpeg",
        "sync_mode": True,
        "enable_safety_checker": True,
    }
    if seed is not None:
        payload["seed"] = seed
    async with httpx.AsyncClient(timeout=httpx.Timeout(240, connect=15)) as http:
        res = await http.post(FAL_URL, json=payload, headers={"Authorization": f"Key {settings.fal_key}"})
        if res.status_code in (401, 403):
            log.error("ai_image.fal_auth status=%s: check FAL_KEY", res.status_code)
            raise HTTPException(503, "AI editing isn't available right now.")
        if res.status_code == 422:
            raise HTTPException(422, "Step1X-Edit couldn't use that photo or prompt.")
        res.raise_for_status()
        body = res.json()
        if any(body.get("has_nsfw_concepts") or []):
            raise HTTPException(422, "That edit was blocked by the safety check.")
        url = ((body.get("images") or [{}])[0] or {}).get("url") or ""
        if url.startswith("data:"):
            return base64.b64decode(url.split(",", 1)[1])
        if url.startswith("https://"):
            img = await http.get(url)
            img.raise_for_status()
            return img.content
    raise HTTPException(502, "Step1X-Edit returned no image.")


async def _self_hosted(settings, image: bytes, prompt: str, seed: int | None) -> bytes:
    headers = {"Authorization": f"Bearer {settings.step1x_edit_token}"} if settings.step1x_edit_token else {}
    data = {"prompt": prompt, "steps": str(settings.step1x_edit_steps)}
    if seed is not None:
        data["seed"] = str(seed)
    async with httpx.AsyncClient(timeout=httpx.Timeout(600, connect=15)) as http:
        res = await http.post(settings.step1x_edit_url.rstrip("/") + "/edit", headers=headers, data=data,
                              files={"image": ("photo.jpg", image, "image/jpeg")})
    if res.status_code in (401, 403):
        log.error("ai_image.step1x_auth status=%s: check STEP1X_EDIT_TOKEN", res.status_code)
        raise HTTPException(503, "AI editing isn't available right now.")
    res.raise_for_status()
    if not res.headers.get("content-type", "").startswith("image/"):
        raise HTTPException(502, "Step1X-Edit returned no image.")
    return res.content


@router.post("/image-edit")
async def edit_image(image: UploadFile = File(...), prompt: str = Form(..., min_length=2, max_length=500),
                     seed: int | None = Form(default=None, ge=0, le=2_147_483_647),
                     user=Depends(get_current_user), c=Depends(get_container)):
    """One prompt-based edit. Returns the edited image (JPEG or PNG)."""
    name = provider(c.settings)
    if name is None:
        raise HTTPException(503, "AI image editing isn't set up on this server yet.")
    await c.cache.rate_limit(user.id, "ai-image-edit", 8)
    data = await image.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise HTTPException(413, "That photo is too large to edit.")
    jpeg, _, _ = await run_in_threadpool(prepare, data)
    prompt = " ".join(prompt.split())
    try:
        result = await (_fal if name == "fal" else _self_hosted)(c.settings, jpeg, prompt, seed)
    except httpx.TimeoutException as exc:
        raise HTTPException(504, "The edit took too long. Try again.") from exc
    except httpx.HTTPError as exc:
        log.warning("ai_image.failed provider=%s reason=%s", name, type(exc).__name__)
        raise HTTPException(502, "AI editing failed. Try again in a moment.") from exc
    if len(result) < 100:
        raise HTTPException(502, "Step1X-Edit returned no image.")
    return Response(result, media_type=_kind(result), headers={"Cache-Control": "no-store", "X-Edit-Provider": name})
