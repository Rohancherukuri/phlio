# Step1X-Edit server for Phlio

Phlio's **Edit with AI** (long-press a photo in a DM or a Room) uses
[Step1X-Edit](https://github.com/stepfun-ai/Step1X-Edit) by StepFun
(Apache-2.0). The model is large, so it runs as its own service. There are
two ways to run it.

## Option A: your own GPU

You need an NVIDIA GPU. StepFun's figures at batch size 1 with CFG:

- about 26–29 GB with CPU offload (the default here);
- about 42–50 GB at full precision;
- about 18 GB with FP8 plus offload, using the community FP8 weights.

A 24 GB card needs the FP8 weights.

```bash
python -m venv .venv && source .venv/bin/activate     # Windows: .venv\Scripts\activate
pip install torch --index-url https://download.pytorch.org/whl/cu124
git clone -b step1xedit https://github.com/Peyton-Chen/diffusers.git
pip install -e ./diffusers
pip install transformers==4.55.0 accelerate fastapi uvicorn python-multipart pillow
python server.py            # listens on :8090, downloads the weights on first edit
```

Environment variables for this server:

- `STEP1X_MODEL`: defaults to `stepfun-ai/Step1X-Edit-v1p1-diffusers`.
- `STEP1X_OFFLOAD=0`: turns CPU offload off when the model fits on the GPU.
- `STEP1X_EDIT_TOKEN`: requires `Authorization: Bearer <token>` on requests.
- `PORT`: defaults to `8090`.

Then add these to the Phlio backend `.env`:

```
IMAGE_EDIT_PROVIDER=step1x
STEP1X_EDIT_URL=http://<gpu-host>:8090
STEP1X_EDIT_TOKEN=<same token, if set>
```

## Option B: hosted Step1X-Edit on fal.ai

fal.ai runs the same model as `fal-ai/step1x-edit` and charges per megapixel
(see fal.ai pricing). Create a key at fal.ai, then add these to the backend `.env`:

```
IMAGE_EDIT_PROVIDER=fal
FAL_KEY=<your fal key>
```

Restart the backend. The app checks `/api/v1/ai/image-edit/status` and
turns the feature on.
