"""Voice typing (dictation) for every text field in the app.

Inspired by OpenWhispr (MIT): speak, and the words land where you were
typing. The app records a short clip while the keyboard is up and posts it
here; Phlio transcribes it and returns plain text.

Engines:
* ``local`` (default): faster-whisper on this server, the same Whisper
  model as Studio captions. Free, private, no key. The model downloads on
  first use.
* ``api``: any OpenAI-compatible ``/audio/transcriptions`` endpoint
  (for example Groq's ``whisper-large-v3-turbo`` or OpenAI), set with
  DICTATION_API_URL / DICTATION_API_KEY / DICTATION_API_MODEL. Bring your
  own key, as in OpenWhispr. If the API fails, the local model is used.
"""

from __future__ import annotations

import logging
import shutil
import subprocess
import tempfile
import threading
from pathlib import Path

import httpx
from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile
from fastapi.concurrency import run_in_threadpool

from app.api.deps import get_container, get_current_user

log = logging.getLogger("phlio.voice")
router = APIRouter(prefix="/voice", tags=["voice"])

MAX_BYTES = 12 * 1024 * 1024
MAX_SECONDS = 180
_LANG = r"^[a-z]{2}$"


def _engine(settings) -> str:
    return "api" if settings.dictation_api_url and settings.dictation_api_key else "local"


_warming: threading.Thread | None = None


def warm_up() -> None:
    """Loads (and on first run downloads) the Whisper model in the background,
    so the first dictation doesn't wait for it."""
    global _warming
    if _warming is not None:
        return

    def load() -> None:
        try:
            from app.domains.messaging.studio_speech import _load_whisper
            _load_whisper()
            log.info("voice.model_ready")
        except Exception:  # noqa: BLE001 - reported again on the first request
            log.exception("voice.model_load_failed")

    _warming = threading.Thread(target=load, name="whisper-warmup", daemon=True)
    _warming.start()


def model_ready() -> bool:
    from app.domains.messaging import studio_speech
    return studio_speech._whisper is not None


@router.get("/status")
async def status(user=Depends(get_current_user), c=Depends(get_container)):
    """Whether voice typing works here, and which engine runs it. Also starts
    loading the local model, so the app calls this when the button appears."""
    local = True
    try:
        import faster_whisper  # noqa: F401
    except ImportError:
        local = False
    engine = _engine(c.settings)
    if local:
        warm_up()
    return {"enabled": local or engine == "api", "engine": engine, "max_seconds": MAX_SECONDS,
            "ready": engine == "api" or (local and model_ready())}


def _to_wav(source: Path, wav: Path) -> float:
    """16 kHz mono WAV for Whisper; returns its length in seconds."""
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise HTTPException(503, "Voice typing needs ffmpeg on the server.")
    try:
        subprocess.run([ffmpeg, "-v", "error", "-nostdin", "-y", "-i", str(source), "-vn", "-ac", "1",
                        "-ar", "16000", "-t", str(MAX_SECONDS), str(wav)],
                       check=True, capture_output=True, timeout=60)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        raise HTTPException(422, "Could not read that recording.") from exc
    return max(0.0, (wav.stat().st_size - 44) / 32000)


def _local_text(wav: Path, language: str | None) -> tuple[str, str | None]:
    from app.domains.messaging.studio_speech import _load_whisper

    model = _load_whisper()

    def run(vad: bool) -> tuple[str, str | None]:
        segments, info = model.transcribe(str(wav), language=language or None, vad_filter=vad, beam_size=5,
                                          condition_on_previous_text=False)
        text = " ".join(s.text.strip() for s in segments if s.text and s.text.strip())
        return text, getattr(info, "language", None)

    try:
        return run(True)
    except HTTPException:
        raise
    except Exception:  # noqa: BLE001 - the VAD (onnxruntime) can fail on some installs
        log.exception("voice.vad_failed; retrying without VAD")
    try:
        return run(False)
    except Exception as exc:  # noqa: BLE001
        log.exception("voice.transcribe_failed")
        raise HTTPException(503, f"Voice typing failed on the server ({type(exc).__name__}). "
                                 "See backend/data/api-error.log.") from exc


async def _api_text(settings, wav: Path, language: str | None) -> tuple[str, str | None]:
    data = {"model": settings.dictation_api_model, "response_format": "json"}
    if language:
        data["language"] = language
    async with httpx.AsyncClient(timeout=httpx.Timeout(60, connect=10)) as http:
        res = await http.post(settings.dictation_api_url.rstrip("/") + "/audio/transcriptions",
                              headers={"Authorization": f"Bearer {settings.dictation_api_key}"},
                              data=data, files={"file": ("speech.wav", wav.read_bytes(), "audio/wav")})
    res.raise_for_status()
    body = res.json()
    return str(body.get("text") or "").strip(), body.get("language") or language


def tidy(text: str) -> str:
    """Whisper's text, trimmed; drops the filler it hallucinates on silence."""
    text = " ".join(text.split())
    if text.lower().strip(" .!") in {"", "you", "thank you", "thanks for watching", "bye"}:
        return ""
    return text


@router.post("/transcribe")
async def transcribe(audio: UploadFile = File(...), language: str | None = Form(default=None, pattern=_LANG),
                     user=Depends(get_current_user), c=Depends(get_container)):
    """Speech → text for the voice typing button."""
    await c.cache.rate_limit(user.id, "voice-typing", 30)
    with tempfile.TemporaryDirectory(prefix="phlio-voice-") as temp:
        source, wav = Path(temp) / "in", Path(temp) / "speech.wav"

        def save() -> None:
            size = 0
            with source.open("wb") as out:
                while chunk := audio.file.read(1024 * 1024):
                    size += len(chunk)
                    if size > MAX_BYTES:
                        raise HTTPException(413, "That recording is too long.")
                    out.write(chunk)
            if size == 0:
                raise HTTPException(422, "The recording was empty.")

        await run_in_threadpool(save)
        seconds = await run_in_threadpool(_to_wav, source, wav)
        if seconds < 0.3:
            return {"text": "", "language": language, "seconds": round(seconds, 2)}
        text, lang, engine = "", language, _engine(c.settings)
        if engine == "api":
            try:
                text, lang = await _api_text(c.settings, wav, language)
            except (httpx.HTTPError, ValueError) as exc:
                log.warning("voice.api_failed %s; using the local model", type(exc).__name__)
                engine = "local"
        if engine == "local":
            text, lang = await run_in_threadpool(_local_text, wav, language)
    return {"text": tidy(text), "language": lang, "seconds": round(seconds, 2), "engine": engine}
