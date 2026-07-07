"""Token-based authentication.

On registration the server issues a cryptographically random token and stores
only its SHA-256 hash. Authenticated endpoints expect the token in the
``Authorization: Bearer <token>`` header; the dependency hashes the presented
token and resolves it to a device, or rejects the request with HTTP 401.
"""

from __future__ import annotations

import hashlib
import secrets

from fastapi import Depends, Header, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.database import SessionLocal
from app.models.device import Device


def generate_token() -> str:
    """Return a new URL-safe random token (~43 characters)."""
    return secrets.token_urlsafe(32)


def hash_token(token: str) -> str:
    """Return the SHA-256 hex digest of a token."""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def get_db():
    """FastAPI dependency yielding a database session and closing it after use."""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def _extract_bearer(authorization: str | None) -> str:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing or malformed Authorization header.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return authorization.split(" ", 1)[1].strip()


def get_current_device(
    authorization: str | None = Header(default=None),
    db: Session = Depends(get_db),
) -> Device:
    """Resolve the authenticated device from the Bearer token, or raise 401."""
    token = _extract_bearer(authorization)
    token_hash = hash_token(token)

    device = db.execute(
        select(Device).where(Device.token_hash == token_hash)
    ).scalar_one_or_none()

    if device is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid device token.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return device
