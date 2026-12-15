"""Kids mode: who is a kid, and what a kid may see.

Anyone under 13 (by the date of birth on their account) is in kids mode.
Kids mode is enforced on the server, not just hidden in the app:

* most of Phlio is locked (``app/middleware/kids_guard.py``);
* Social shows only posts and videos their creators marked "Made for
  kids" that also pass the strict text check;
* Stream shows only titles rated for children (G / TV-Y / TV-G / "All
  Ages"…), or family / children / animation titles with no mature genres;
* Shop shows toys, books, art and sports items only, and buying needs a
  parent: their PIN, then the payment sheet asking for card or UPI;
* comments by kids, and comments anywhere on made-for-kids content, go
  through a strict filter (no swearing, adult topics, contact details,
  links or "meet up" talk); comments kids see are filtered the same way.
"""

from __future__ import annotations

import datetime as dt
import re
import unicodedata

KIDS_AGE = 13


def age_on(birth: dt.date, today: dt.date | None = None) -> int:
    today = today or dt.datetime.now(dt.UTC).date()
    return today.year - birth.year - ((today.month, today.day) < (birth.month, birth.day))


def age_of(user) -> int | None:
    birth = getattr(user, "date_of_birth", None)
    return age_on(birth) if birth else None


def is_kid(user) -> bool:
    age = age_of(user)
    return age is not None and age < KIDS_AGE


# -- strict text check ----------------------------------------------------------------

# Words and stems kids shouldn't see or write: swearing, sexual content, drugs,
# violence and self-harm, and common Hindi / Telugu abuse (transliterated).
_BLOCKED = [
    # swearing / insults
    r"f+u+c+k\w*", r"sh+i+t+\w*", r"bitch\w*", r"bastard\w*", r"ass(hole)?s?", r"dicks?", r"dickhead", r"cunt\w*",
    r"piss\w*", r"crap", r"damn\w*", r"wtf", r"stfu", r"moron\w*", r"retard\w*", r"idiot\w*", r"stupid",
    r"slut\w*", r"whore\w*", r"hoe", r"loser\w*", r"ugly", r"fat ?ass", r"kys",
    # sexual
    r"sex\w*", r"porn\w*", r"nude\w*", r"naked", r"boob\w*", r"tits?", r"penis\w*", r"vagina\w*", r"horny",
    r"onlyfans", r"nsfw", r"adults? only", r"xxx", r"hentai", r"erotic\w*", r"fetish\w*", r"kiss me", r"sexy",
    r"hot ?pics?", r"send (me )?(a )?(pic|pics|photo|photos|nudes?)",
    # drugs, alcohol, gambling
    r"weed", r"cocaine", r"heroin", r"meth\b", r"drugs?", r"vape\w*", r"beer\w*", r"vodka", r"whisk(e)?y",
    r"alcohol\w*", r"drunk", r"high af", r"bet(ting)? app", r"casino\w*", r"gambl\w*",
    # violence, weapons, self-harm
    r"kill\w*", r"murder\w*", r"suicid\w*", r"self ?harm", r"cut myself", r"die\b", r"dead\b", r"gun\w*",
    r"shoot\w*", r"bomb\w*", r"terror\w*", r"blood\w*", r"gore\w*", r"stab\w*", r"rape\w*",
    # Hindi / Telugu abuse (common transliterations)
    r"chut\w*", r"chutiya\w*", r"madarchod\w*", r"behenchod\w*", r"bhenchod\w*", r"bc", r"mc", r"bsdk",
    r"gaand\w*", r"gandu\w*", r"lund\w*", r"randi\w*", r"harami\w*", r"kutt?(a|i|e)\b", r"saala\w*",
    r"lanja\w*", r"dengu\w*", r"puku\w*", r"modda\w*", r"gudda\w*",
]
_WORDS = re.compile(r"\b(?:" + "|".join(_BLOCKED) + r")\b", re.IGNORECASE)

# Personal details and "let's talk somewhere else": never from or to a kid.
_CONTACT = [
    re.compile(r"(?:\+?\d[\s\-().]?){7,}"),                             # phone numbers
    re.compile(r"[\w.+-]+@[\w-]+\.[\w.]+"),                             # emails
    re.compile(r"(?:https?://|www\.)\S+|\b\S+\.(?:com|in|net|org|io|me|app|ly|gg)\b", re.I),  # links
    re.compile(r"\b(?:whats\s?app|snap(chat)?|insta(gram)?|telegram|discord|kik|wickr|signal)\b", re.I),
    re.compile(r"\b(?:my|your|ur)\s+(?:address|house|home|school|number|phone|location)\b", re.I),
    re.compile(r"\b(?:where\s+(?:do\s+)?(?:you|u)\s+live|how\s+old\s+(?:are\s+)?(?:you|u)|meet\s+(?:me|up)|"
               r"dm\s+me|text\s+me|call\s+me|our\s+secret|don'?t\s+tell\s+(?:your|ur)\s+(?:mom|dad|parents))\b", re.I),
]

_LEET = str.maketrans({"0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i"})


def _normal(text: str) -> str:
    text = unicodedata.normalize("NFKD", text or "")
    text = "".join(ch for ch in text if not unicodedata.combining(ch)).lower()
    text = text.translate(_LEET)
    # "f.u.c.k", "s h i t": join single letters split by dots, dashes or spaces.
    text = re.sub(r"\b(?:\w[\s.\-_*]){2,}\w\b", lambda m: re.sub(r"[\s.\-_*]", "", m.group(0)), text)
    return re.sub(r"(.)\1{2,}", r"\1\1", text)  # "shiiiit" -> "shiit"


def problems(text: str) -> list[str]:
    """Why a text isn't OK for kids ([] when it is)."""
    if not text or not text.strip():
        return []
    raw, norm = text, _normal(text)
    found = []
    if _WORDS.search(norm) or _WORDS.search(raw):
        found.append("words")
    if any(p.search(raw) or p.search(norm) for p in _CONTACT):
        found.append("contact")
    return found


def kid_safe_text(*texts: str | None) -> bool:
    return not any(problems(t or "") for t in texts)


# -- Stream ---------------------------------------------------------------------------

_KID_RATINGS = ("g - all ages", "pg - children", "tv-y", "tv-y7", "tv-g", "all ages", "children", "u")
_KID_GENRES = {"children", "kids", "family", "animation", "anime for kids", "educational"}
_MATURE_GENRES = {"horror", "thriller", "crime", "war", "adult", "erotica", "hentai", "ecchi", "gore",
                  "psychological", "mystery", "drama", "romance", "supernatural", "suspense"}


def kid_safe_stream(item: dict) -> bool:
    """A Stream catalogue item (presentation dict) a child may see."""
    category = (item.get("category") or "").lower()
    if category in ("podcasts",):
        return False
    if not kid_safe_text(item.get("title"), item.get("description")):
        return False
    genres = {str(g).strip().lower() for g in item.get("genres") or []}
    if genres & _MATURE_GENRES:
        return False
    rating = str(item.get("age_rating") or "").strip().lower()
    if rating:
        return rating in _KID_RATINGS or rating.split(" ")[0] in ("g", "tv-y", "tv-y7", "tv-g", "u")
    if category == "music":
        return True
    return bool(genres & _KID_GENRES)


# -- Shop -----------------------------------------------------------------------------

KID_SHOP_CATEGORIES = {"toys_and_games", "books_and_education", "art_and_handmade", "sports_and_fitness"}


def kid_safe_product(product) -> bool:
    category = str(getattr(product, "category", "") or "")
    return category in KID_SHOP_CATEGORIES and kid_safe_text(getattr(product, "title", ""),
                                                              getattr(product, "description", ""))


# -- server areas ---------------------------------------------------------------------

# Path prefixes (after /api/v1) closed in kids mode.
LOCKED = (
    "/messaging", "/rooms", "/pay", "/book", "/agent", "/news", "/realtime", "/social/creators",
    "/blends", "/watch", "/explore/places", "/places", "/memberships", "/ai", "/stream/anime",
    "/stream/similar", "/social/moments", "/social/notes", "/social/snap-lists", "/activities",
    "/content/news", "/content/book", "/content/pay", "/content/rooms", "/content/agent",
)
# Still allowed inside a locked area: a parent-approved Shop payment.
PARENT_APPROVED = ("/pay/gateway/orders", "/pay/gateway/config")
# Kids watch and comment, but don't publish posts or videos.
READ_ONLY = {("POST", "/social/posts"), ("POST", "/social/videos"), ("POST", "/social/composer/upload"),
             ("POST", "/social/memories")}


def kid_safe_audius(item: dict) -> bool:
    """An Audius track, playlist or artist (API JSON) that passes the strict check."""
    user = item.get("user") if isinstance(item.get("user"), dict) else {}
    return kid_safe_text(item.get("title"), item.get("playlist_name"), item.get("tags"), item.get("description"),
                         item.get("mood"), item.get("name"), item.get("bio"), user.get("name"))
