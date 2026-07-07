"""Shared API dependencies.

Re-exports the database/session and authentication dependencies, and provides a
small helper for extracting the client IP for audit logging.
"""

from __future__ import annotations

from fastapi import Request

from app.security import get_current_device, get_db

__all__ = ["get_db", "get_current_device", "client_ip"]


def client_ip(request: Request) -> str | None:
    """Best-effort client IP for audit records."""
    if request.client:
        return request.client.host
    return None
