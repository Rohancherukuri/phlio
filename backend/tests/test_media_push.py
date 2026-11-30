"""Moments and snaps are uploaded to object storage as soon as they're posted."""
from pathlib import Path

from app.config import Settings
from app.infrastructure import media_sync


class FakeStore:
    def __init__(self, bucket, log):
        self.bucket, self.log = bucket, log

    def put_file(self, key, path, content_type=None):
        self.log.append((self.bucket, key, Path(path).read_bytes()))

    def close(self):
        pass


def settings(tmp_path: Path) -> Settings:
    return Settings(media_root=str(tmp_path / "media"), object_store_endpoint="https://r2.example",
                    object_store_bucket="media", object_store_state_bucket="state",
                    object_store_access_key="k", object_store_secret_key="s")


def test_push_routes_public_and_private_files(tmp_path, monkeypatch):
    log = []
    monkeypatch.setattr(media_sync, "store_from_settings", lambda s: FakeStore("media", log))
    monkeypatch.setattr(media_sync, "state_store_from_settings", lambda s: FakeStore("state", log))
    cfg = settings(tmp_path)
    moment = tmp_path / "media" / "social_moments" / "a.jpg"
    snap = tmp_path / "media_private_memories" / "b.mp4"
    outside = tmp_path / "elsewhere.txt"
    for f, body in ((moment, b"m"), (snap, b"s"), (outside, b"x")):
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(body)

    assert media_sync.push_files(cfg, [moment, snap, outside, tmp_path / "missing.jpg"]) == 2
    assert ("media", "social_moments/a.jpg", b"m") in log
    assert ("state", "_state/private_memories/b.mp4", b"s") in log
    # Private snaps never reach the public media bucket.
    assert not any(b == "media" and "b.mp4" in k for b, k, _ in log)


def test_periodic_sync_skips_files_already_pushed(tmp_path, monkeypatch):
    log = []
    monkeypatch.setattr(media_sync, "store_from_settings", lambda s: FakeStore("media", log))
    monkeypatch.setattr(media_sync, "state_store_from_settings", lambda s: FakeStore("state", log))
    monkeypatch.setattr(media_sync, "state_databases", lambda s: [])
    cfg = settings(tmp_path)
    sync = media_sync.StateSync(cfg)
    moment = tmp_path / "media" / "social_moments" / "c.jpg"
    moment.parent.mkdir(parents=True)
    moment.write_bytes(b"c")
    import os, time
    old = time.time() - 60
    os.utime(moment, (old, old))
    media_sync.push_files(cfg, [moment])
    log.clear()
    assert sync.run_once() == 0 and log == []


def test_push_soon_is_a_no_op_without_object_storage(tmp_path):
    media_sync.push_soon(Settings(media_root=str(tmp_path / "media")), tmp_path / "x.jpg")
