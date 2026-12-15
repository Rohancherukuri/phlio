import datetime as dt

from app.domains.kids import policy


def _years_ago(n):
    today = dt.date.today()
    return today.replace(year=today.year - n) if not (today.month == 2 and today.day == 29) else dt.date(today.year - n, 3, 1)


async def _signup(client, username, birthday=None):
    body = dict(full_name=username.title(), username=username, email=f"{username}@example.com",
                password="password123")
    if birthday:
        body["date_of_birth"] = birthday.isoformat()
    r = await client.post("/api/v1/auth/register", json=body)
    assert r.status_code == 201, r.text
    return {"Authorization": "Bearer " + r.json()["tokens"]["access_token"]}


def test_strict_text_policy():
    assert policy.problems("What a lovely drawing!") == []
    assert "words" in policy.problems("this is sh1t")
    assert "words" in policy.problems("f.u.c.k this")
    assert "contact" in policy.problems("call me on +91 98765 43210")
    assert "contact" in policy.problems("add me on snapchat")
    assert "contact" in policy.problems("where do you live?")
    assert "contact" in policy.problems("visit cool-site.com")
    assert policy.kid_safe_stream(dict(category="Movies", title="Big Buck Bunny", genres=["Animation", "Comedy"]))
    assert not policy.kid_safe_stream(dict(category="Movies", title="Tears of Steel", genres=["Science fiction"]))
    assert policy.kid_safe_stream(dict(category="Anime", title="X", age_rating="G - All Ages", genres=["Comedy"]))
    assert not policy.kid_safe_stream(dict(category="Anime", title="X", age_rating="R - 17+", genres=["Action"]))
    assert not policy.kid_safe_stream(dict(category="TV Series", title="X", genres=["Family", "Horror"]))
    assert policy.age_on(dt.date(2015, 6, 1), dt.date(2026, 5, 31)) == 10


async def test_kids_mode_locks_areas_and_gates_shop_payments(client, settings):
    kid = await _signup(client, "littlekid", _years_ago(10))
    status = (await client.get("/api/v1/kids/status", headers=kid)).json()
    assert status["kids_mode"] is True and status["age"] == 10 and status["allowed"] == ["social", "stream", "shop"]
    for path in ("/api/v1/messaging/inbox", "/api/v1/rooms", "/api/v1/pay/profile", "/api/v1/news",
                 "/api/v1/content/news"):
        r = await client.get(path, headers=kid)
        assert r.status_code == 403 and r.json()["kids_mode"] is True, path
    r = await client.post("/api/v1/social/posts", headers=kid, json={"text": "hi"})
    assert r.status_code == 403
    order = {"amount_minor_units": 500, "request_id": "8d3c6c8e-4b1f-4f63-9a3e-2f6a9e7f1b11"}
    r = await client.post("/api/v1/pay/gateway/orders", headers=kid, json=order)
    assert r.status_code == 403 and r.json()["parent_approval"] is True
    assert (await client.post("/api/v1/kids/parent/approve", headers=kid, json={"pin": "4321"})).status_code == 409
    assert (await client.put("/api/v1/kids/parent/pin", headers=kid, json={"pin": "4321"})).status_code == 200
    assert (await client.put("/api/v1/kids/parent/pin", headers=kid, json={"pin": "1111"})).status_code == 403
    assert (await client.post("/api/v1/kids/parent/approve", headers=kid, json={"pin": "0000"})).status_code == 403
    token = (await client.post("/api/v1/kids/parent/approve", headers=kid, json={"pin": "4321"})).json()["token"]
    r = await client.post("/api/v1/pay/gateway/orders", headers={**kid, "X-Parent-Approval": token}, json=order)
    assert r.status_code != 403  # past the kids guard (sandbox not configured in tests)
    # Adults are unaffected.
    adult = await _signup(client, "grownup", _years_ago(30))
    assert (await client.get("/api/v1/kids/status", headers=adult)).json()["kids_mode"] is False
    assert (await client.get("/api/v1/content/news", headers=adult)).status_code != 403


async def test_kids_feed_shows_made_for_kids_and_comments_are_strict(client, auth_headers):
    kid = await _signup(client, "smallfry", _years_ago(9))
    plain = (await client.post("/api/v1/social/posts", headers=auth_headers, json={"text": "Grown-up news"})).json()
    kids_post = (await client.post("/api/v1/social/posts", headers=auth_headers,
                                   json={"text": "Let's draw a cat!", "made_for_kids": True})).json()
    feed = (await client.get("/api/v1/social/feed", headers=kid)).json()["items"]
    ids = {p["id"] for p in feed}
    assert kids_post["id"] in ids and plain["id"] not in ids
    adult_feed = {p["id"] for p in (await client.get("/api/v1/social/feed", headers=auth_headers)).json()["items"]}
    assert {plain["id"], kids_post["id"]} <= adult_feed
    assert (await client.get(f"/api/v1/social/posts/{plain['id']}", headers=kid)).status_code == 404
    # Kids' comments are checked strictly.
    url = f"/api/v1/social/posts/{kids_post['id']}/comments"
    assert (await client.post(url, headers=kid, json={"text": "this is shit"})).status_code == 422
    r = await client.post(url, headers=kid, json={"text": "text me 9876543210"})
    assert r.status_code == 422 and "contact" in r.json()["detail"]
    assert (await client.post(url, headers=kid, json={"text": "So cute!"})).status_code == 201
    # So are grown-ups' comments on made-for-kids posts, but not elsewhere.
    assert (await client.post(url, headers=auth_headers, json={"text": "damn nice"})).status_code == 422
    other = f"/api/v1/social/posts/{plain['id']}/comments"
    assert (await client.post(other, headers=auth_headers, json={"text": "damn nice"})).status_code == 201
    # Marking an existing post as made for kids (creator only).
    r = await client.put("/api/v1/kids/made-for-kids", headers=auth_headers,
                         json={"path": f"social/{plain['id']}", "made_for_kids": True})
    assert r.status_code == 200
    assert (await client.put("/api/v1/kids/made-for-kids", headers=kid,
                             json={"path": f"social/{plain['id']}", "made_for_kids": False})).status_code in (403, 404)


async def test_birthday_once_switches_on_kids_mode(client):
    who = await _signup(client, "nobday")
    assert (await client.get("/api/v1/kids/status", headers=who)).json()["needs_birthday"] is True
    assert (await client.get("/api/v1/content/news", headers=who)).status_code != 403
    r = await client.post("/api/v1/kids/birthday", headers=who, json={"date_of_birth": _years_ago(11).isoformat()})
    assert r.status_code == 200 and r.json()["kids_mode"] is True
    assert (await client.get("/api/v1/content/news", headers=who)).status_code == 403
    r = await client.post("/api/v1/kids/birthday", headers=who, json={"date_of_birth": _years_ago(30).isoformat()})
    assert r.status_code == 409


async def test_audius_results_are_filtered_for_kids(client, monkeypatch):
    from app.api.v1 import audius
    kid = await _signup(client, "musickid", _years_ago(8))

    async def fake(settings, path, params=None, ttl=600):
        return {"data": [{"id": "a1", "title": "Happy Song", "user": {"name": "Sunny"}},
                         {"id": "a2", "title": "F*** this (explicit)", "tags": "shit,rap", "user": {"name": "X"}}]}

    monkeypatch.setattr(audius, "audius_get", fake)
    audius._responses.items.clear()
    r = await client.get("/api/v1/music/audius/tracks/trending", headers=kid)
    assert r.status_code == 200 and [t["id"] for t in r.json()["data"]] == ["a1"]
