import io

import httpx
import pytest
from PIL import Image


def _png(size=(64, 48)):
    buf = io.BytesIO()
    Image.new("RGB", size, (200, 120, 40)).save(buf, "PNG")
    return buf.getvalue()


async def test_voice_typing_transcribes_with_local_whisper(client, auth_headers, monkeypatch):
    from app.api.v1 import voice

    seen = {}
    monkeypatch.setattr(voice, "_to_wav", lambda source, wav: (wav.write_bytes(b"RIFF"), 2.5)[1])

    def fake_local(wav, language):
        seen["language"] = language
        return "  hello   from   phlio ", "en"

    monkeypatch.setattr(voice, "_local_text", fake_local)
    r = await client.post("/api/v1/voice/transcribe", headers=auth_headers,
                          files={"audio": ("d.m4a", b"fake-audio", "audio/mp4")}, data={"language": "en"})
    assert r.status_code == 200, r.text
    assert r.json()["text"] == "hello from phlio" and r.json()["engine"] == "local"
    assert seen["language"] == "en"
    assert (await client.post("/api/v1/voice/transcribe",
                              files={"audio": ("d.m4a", b"x", "audio/mp4")})).status_code == 401
    bad = await client.post("/api/v1/voice/transcribe", headers=auth_headers,
                            files={"audio": ("d.m4a", b"x", "audio/mp4")}, data={"language": "english"})
    assert bad.status_code == 422


async def test_voice_typing_drops_silence_and_falls_back_from_api(client, auth_headers, settings, monkeypatch):
    from app.api.v1 import voice

    settings.dictation_api_url = "https://stt.example/v1"
    settings.dictation_api_key = "k"
    monkeypatch.setattr(voice, "_to_wav", lambda source, wav: (wav.write_bytes(b"RIFF"), 3.0)[1])

    async def down(*a, **k):
        raise httpx.ConnectError("down")

    monkeypatch.setattr(voice, "_api_text", down)
    monkeypatch.setattr(voice, "_local_text", lambda wav, language: ("Thank you.", None))
    r = await client.post("/api/v1/voice/transcribe", headers=auth_headers,
                          files={"audio": ("d.m4a", b"fake", "audio/mp4")})
    assert r.status_code == 200 and r.json() == {"text": "", "language": None, "seconds": 3.0, "engine": "local"}


async def test_image_edit_is_off_until_configured(client, auth_headers):
    r = await client.get("/api/v1/ai/image-edit/status", headers=auth_headers)
    assert r.json()["enabled"] is False
    r = await client.post("/api/v1/ai/image-edit", headers=auth_headers,
                          files={"image": ("p.png", _png(), "image/png")}, data={"prompt": "make it blue"})
    assert r.status_code == 503


async def test_image_edit_through_fal_step1x(client, auth_headers, settings, monkeypatch):
    from app.api.v1 import ai_image

    settings.fal_key = "fal-test"
    calls = []

    async def fake_fal(s, image, prompt, seed):
        calls.append((prompt, seed))
        with Image.open(io.BytesIO(image)) as img:
            assert img.format == "JPEG" and max(img.size) <= 1024
        return _png((32, 32))

    monkeypatch.setattr(ai_image, "_fal", fake_fal)
    assert (await client.get("/api/v1/ai/image-edit/status", headers=auth_headers)).json()["provider"] == "fal"
    r = await client.post("/api/v1/ai/image-edit", headers=auth_headers,
                          files={"image": ("p.png", _png((2000, 1500)), "image/png")},
                          data={"prompt": "  make   it golden hour ", "seed": "7"})
    assert r.status_code == 200, r.text
    assert r.headers["content-type"] == "image/png" and r.content.startswith(b"\x89PNG")
    assert calls == [("make it golden hour", 7)]
    bad = await client.post("/api/v1/ai/image-edit", headers=auth_headers,
                            files={"image": ("p.png", b"not an image", "image/png")}, data={"prompt": "hi there"})
    assert bad.status_code == 422


async def test_fal_request_shape_and_safety(monkeypatch, settings):
    from app.api.v1 import ai_image

    settings.fal_key = "fal-test"
    sent = {}

    class Client:
        def __init__(self, **kw): pass
        async def __aenter__(self): return self
        async def __aexit__(self, *a): pass
        async def post(self, url, json=None, headers=None):
            sent.update(url=url, json=json, headers=headers)
            flagged = json["prompt"] == "bad"
            return httpx.Response(200, json={"images": [{"url": "data:image/jpeg;base64,/9j/AAAA"}],
                                             "has_nsfw_concepts": [flagged]},
                                  request=httpx.Request("POST", url))

    monkeypatch.setattr(ai_image.httpx, "AsyncClient", Client)
    out = await ai_image._fal(settings, b"jpeg", "add a hat", 3)
    assert out == __import__("base64").b64decode("/9j/AAAA")
    assert sent["url"] == "https://fal.run/fal-ai/step1x-edit" and sent["headers"]["Authorization"] == "Key fal-test"
    assert sent["json"]["image_url"].startswith("data:image/jpeg;base64,") and sent["json"]["seed"] == 3
    with pytest.raises(Exception) as err:
        await ai_image._fal(settings, b"jpeg", "bad", None)
    assert getattr(err.value, "status_code", None) == 422


async def test_voice_status_warms_model_and_transcribe_errors_are_reported(client, auth_headers, monkeypatch):
    from app.api.v1 import voice

    warmed = []
    monkeypatch.setattr(voice, "warm_up", lambda: warmed.append(1))
    r = await client.get("/api/v1/voice/status", headers=auth_headers)
    assert r.status_code == 200 and warmed == [1] and "ready" in r.json()

    class Model:
        calls = []

        def transcribe(self, path, vad_filter, **kw):
            self.calls.append(vad_filter)
            raise RuntimeError("boom")

    from app.domains.messaging import studio_speech
    monkeypatch.setattr(studio_speech, "_load_whisper", lambda: Model())
    monkeypatch.setattr(voice, "_to_wav", lambda source, wav: (wav.write_bytes(b"RIFF"), 2.0)[1])
    r = await client.post("/api/v1/voice/transcribe", headers=auth_headers,
                          files={"audio": ("d.m4a", b"fake", "audio/mp4")})
    assert r.status_code == 503 and "RuntimeError" in r.json()["detail"]
    assert Model.calls == [True, False]  # retried without VAD
