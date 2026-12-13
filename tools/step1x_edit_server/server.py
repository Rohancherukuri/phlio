"""A small HTTP server around Step1X-Edit (stepfun-ai, Apache-2.0) for Phlio.

Run it on a machine with a big NVIDIA GPU (see README.md), then point the
Phlio backend at it with STEP1X_EDIT_URL=http://<host>:8090.

POST /edit  (multipart: image, prompt, [seed], [steps])  -> image/jpeg
GET  /health                                             -> {"ok": true, ...}
"""

from __future__ import annotations

import io
import os
import threading

import torch
from fastapi import FastAPI, File, Form, Header, HTTPException, Response, UploadFile
from PIL import Image, ImageOps

MODEL = os.environ.get("STEP1X_MODEL", "stepfun-ai/Step1X-Edit-v1p1-diffusers")
TOKEN = os.environ.get("STEP1X_EDIT_TOKEN", "")
OFFLOAD = os.environ.get("STEP1X_OFFLOAD", "1") == "1"  # CPU offload: ~26 GB instead of ~45 GB

app = FastAPI(title="Step1X-Edit for Phlio")
_lock = threading.Lock()
_pipe = None


def pipe():
    global _pipe
    if _pipe is None:
        from diffusers import Step1XEditPipeline  # from the step1xedit diffusers branch (README)

        p = Step1XEditPipeline.from_pretrained(MODEL, torch_dtype=torch.bfloat16)
        if OFFLOAD:
            p.enable_model_cpu_offload()
        else:
            p.to("cuda")
        _pipe = p
    return _pipe


@app.get("/health")
def health():
    return {"ok": True, "model": MODEL, "cuda": torch.cuda.is_available(), "loaded": _pipe is not None}


@app.post("/edit")
def edit(image: UploadFile = File(...), prompt: str = Form(..., min_length=2, max_length=500),
         seed: int | None = Form(default=None), steps: int = Form(default=28, ge=8, le=50),
         authorization: str = Header(default="")):
    if TOKEN and authorization != f"Bearer {TOKEN}":
        raise HTTPException(401, "Bad token.")
    try:
        img = ImageOps.exif_transpose(Image.open(io.BytesIO(image.file.read()))).convert("RGB")
    except OSError as exc:
        raise HTTPException(422, "Not an image.") from exc
    generator = torch.Generator().manual_seed(seed if seed is not None else int.from_bytes(os.urandom(4), "big"))
    with _lock:  # one edit at a time per GPU
        out = pipe()(image=img, prompt=prompt, num_inference_steps=steps, size_level=1024,
                     guidance_scale=6.0, generator=generator).images[0]
    buf = io.BytesIO()
    out.convert("RGB").save(buf, "JPEG", quality=94)
    return Response(buf.getvalue(), media_type="image/jpeg")


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host=os.environ.get("HOST", "0.0.0.0"), port=int(os.environ.get("PORT", "8090")))
