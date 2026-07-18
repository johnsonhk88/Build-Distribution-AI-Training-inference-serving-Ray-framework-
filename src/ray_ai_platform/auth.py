from __future__ import annotations

import hmac


class AuthError(Exception):
    def __init__(self, message: str, status_code: int = 401) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message


def require_remote_api_key(authorization: str | None, expected_key: str) -> None:
    if not expected_key:
        raise AuthError("remote API key is not configured", status_code=401)

    if not authorization:
        raise AuthError("missing authorization header", status_code=401)

    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise AuthError("invalid authorization scheme", status_code=401)

    if not hmac.compare_digest(token.encode("utf-8"), expected_key.encode("utf-8")):
        raise AuthError("invalid API key", status_code=401)
