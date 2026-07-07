"""POST /ack - record the result of an executed command.

The agent reports the outcome of a previously dispatched command. The command
must belong to the authenticated device. Maps the agent's result status onto the
command lifecycle (completed/failed) and stores the detail for the audit trail.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import client_ip, get_current_device, get_db
from app.logging_config import get_logger
from app.models.command import Command
from app.models.device import Device
from app.schemas import AckRequest, AckResponse
from app.services.audit import write_audit

router = APIRouter(tags=["agent"])
logger = get_logger(__name__)

# Map agent-reported result statuses onto command lifecycle states.
_STATUS_MAP = {"success": "completed", "failed": "failed", "skipped": "completed"}


@router.post("/ack", response_model=AckResponse)
def acknowledge_command(
    payload: AckRequest,
    request: Request,
    device: Device = Depends(get_current_device),
    db: Session = Depends(get_db),
) -> AckResponse:
    command = db.execute(
        select(Command).where(
            Command.id == payload.command_id,
            Command.device_id == device.id,
        )
    ).scalar_one_or_none()

    if command is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Command not found for this device.",
        )

    command.status = _STATUS_MAP.get(payload.status, "completed")
    command.result_status = payload.status
    command.result_message = payload.message
    command.result_data = payload.data
    command.completed_at = datetime.now(timezone.utc)

    write_audit(
        db,
        actor="agent",
        action="command_acknowledged",
        device_id=device.id,
        detail=f"command_id={command.id} type={command.type} result={payload.status}",
        source_ip=client_ip(request),
    )
    db.commit()

    logger.info(
        "Command %s (%s) on device_id=%s acked: %s",
        command.id, command.type, device.id, payload.status,
    )
    return AckResponse()
