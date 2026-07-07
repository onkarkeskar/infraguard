"""Audit logging helper.

A single function to append an entry to the platform audit trail, used by the
route handlers to record registrations, reports, and command activity.
"""

from __future__ import annotations

from sqlalchemy.orm import Session

from app.models.audit_log import AuditLog


def write_audit(
    db: Session,
    *,
    actor: str,
    action: str,
    device_id: int | None = None,
    detail: str | None = None,
    source_ip: str | None = None,
) -> None:
    """Append an audit record. The caller is responsible for committing."""
    db.add(
        AuditLog(
            actor=actor,
            action=action,
            device_id=device_id,
            detail=detail,
            source_ip=source_ip,
        )
    )
