"""POST /register - device enrollment.

Unauthenticated bootstrap endpoint. If a shared enrollment secret is configured,
it must be supplied in the ``X-Enroll-Secret`` header. Returns a device id and a
freshly generated token (the only time the plaintext token is ever returned).
Re-registering an existing hostname rotates its token.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, Header, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import client_ip, get_db
from app.config import settings
from app.logging_config import get_logger
from app.models.device import Device
from app.schemas import RegisterRequest, RegisterResponse
from app.security import generate_token, hash_token
from app.services.audit import write_audit

router = APIRouter(tags=["agent"])
logger = get_logger(__name__)


@router.post("/register", response_model=RegisterResponse)
def register_device(
    payload: RegisterRequest,
    request: Request,
    x_enroll_secret: str | None = Header(default=None),
    db: Session = Depends(get_db),
) -> RegisterResponse:
    # Optional shared-secret gate on enrollment.
    if settings.enrollment_secret:
        if x_enroll_secret != settings.enrollment_secret:
            logger.warning("Rejected registration for %s: bad enrollment secret.", payload.hostname)
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Invalid enrollment secret.",
            )

    token = generate_token()
    token_hash = hash_token(token)
    now = datetime.now(timezone.utc)

    device = db.execute(
        select(Device).where(Device.hostname == payload.hostname)
    ).scalar_one_or_none()

    if device is None:
        device = Device(
            hostname=payload.hostname,
            token_hash=token_hash,
            logged_in_user=payload.logged_in_user,
            ip_address=payload.ip_address,
            mac_address=payload.mac_address,
            os_name=payload.os_name,
            os_build=payload.os_build,
            os_version=payload.os_version,
            domain=payload.domain,
            agent_version=payload.agent_version,
            status="online",
            first_seen=now,
            last_seen=now,
        )
        db.add(device)
        action = "device_registered"
    else:
        # Re-enrollment: rotate the token and refresh inventory.
        device.token_hash = token_hash
        device.logged_in_user = payload.logged_in_user or device.logged_in_user
        device.ip_address = payload.ip_address or device.ip_address
        device.mac_address = payload.mac_address or device.mac_address
        device.os_name = payload.os_name or device.os_name
        device.os_build = payload.os_build or device.os_build
        device.os_version = payload.os_version or device.os_version
        device.domain = payload.domain or device.domain
        device.agent_version = payload.agent_version or device.agent_version
        device.status = "online"
        device.last_seen = now
        action = "device_reregistered"

    db.flush()  # assign device.id

    write_audit(
        db,
        actor="agent",
        action=action,
        device_id=device.id,
        detail=f"hostname={payload.hostname}",
        source_ip=client_ip(request),
    )
    db.commit()

    logger.info("%s: device_id=%s hostname=%s", action, device.id, payload.hostname)
    return RegisterResponse(device_id=device.id, device_token=token)
