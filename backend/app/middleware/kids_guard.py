"""Kids mode on the server: closes the parts of Phlio kids can't use.

For a signed-in account under 13 (see ``app/domains/kids/policy.py``) a
request to a locked area gets ``403 {"detail": ..., "kids_mode": true}``.
Shop payments are allowed only with a parent's approval token
(``X-Parent-Approval``, from ``POST /kids/parent/approve``).
"""

from __future__ import annotations

import time

from starlette.middleware.base import BaseHTTPMiddleware, RequestResponseEndpoint
from starlette.requests import Request
from starlette.responses import JSONResponse, Response

from app.domains.kids import policy

_cache: dict[str, tuple[float, bool]] = {}
_TTL = 60.0


def forget(user_id: str) -> None:
    """Drop the cached kid flag (after a birthday is set)."""
    _cache.pop(user_id, None)


async def kid_user(request: Request, user_id: str) -> bool:
    hit = _cache.get(user_id)
    if hit and time.monotonic() - hit[0] < _TTL:
        return hit[1]
    container = getattr(request.app.state, "container", None)
    if container is None:
        return False
    user = await container.identity_repository.get_by_id(user_id)
    flag = bool(user and policy.is_kid(user))
    if len(_cache) > 20000:
        _cache.clear()
    _cache[user_id] = (time.monotonic(), flag)
    return flag


def _user_id(request: Request) -> str | None:
    header = request.headers.get("authorization", "")
    if not header.lower().startswith("bearer "):
        return None
    try:
        from app.infrastructure.security.jwt import decode_token

        return decode_token(header.split(" ", 1)[1].strip(), "access", request.app.state.settings)
    except Exception:  # noqa: BLE001 - endpoints answer bad tokens themselves
        return None


def _locked(method: str, path: str) -> bool:
    if (method, path.rstrip("/")) in policy.READ_ONLY:
        return True
    return any(path == p or path.startswith(p + "/") for p in policy.LOCKED)


class KidsGuardMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request: Request, call_next: RequestResponseEndpoint) -> Response:
        prefix = request.app.state.settings.api_v1_prefix
        path = request.url.path
        if request.method == "OPTIONS" or not path.startswith(prefix + "/"):
            return await call_next(request)
        path = path[len(prefix):]
        if not _locked(request.method, path):
            return await call_next(request)
        user_id = _user_id(request)
        if not user_id or not await kid_user(request, user_id):
            return await call_next(request)
        if any(path == p or path.startswith(p + "/") for p in policy.PARENT_APPROVED):
            from app.api.v1.kids import approval_ok

            if approval_ok(request.app.state.settings, user_id, request.headers.get("x-parent-approval", "")):
                return await call_next(request)
            return JSONResponse({"detail": "A parent needs to approve this purchase.", "kids_mode": True,
                                 "parent_approval": True}, status_code=403)
        return JSONResponse({"detail": "This part of Phlio is for grown-ups. Ask a parent.", "kids_mode": True},
                            status_code=403)
