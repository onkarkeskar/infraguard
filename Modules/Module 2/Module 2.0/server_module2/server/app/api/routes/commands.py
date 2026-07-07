"""GET /commands - return approved commands for the authenticated device.

Only commands in the ``approved`` state are dispatched. Returning them marks each
as ``sent`` so it is not dispatched twice. Approval itself happens elsewhere (a
later dashboard module); this endpoint never creates or approves commands.
"""

from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from app.api.deps import get_current_device, get_db
from app.logging_config import get_logger
from app.models.command import Command
from app.models.device import Device
from app.schemas import CommandOut, CommandsResponse

router = APIRouter(tags=["agent"])
logger = get_logger(__name__)


@router.get("/commands", response_model=CommandsResponse)
def get_commands(
    device: Device = Depends(get_current_device),
    db: Session = Depends(get_db),
) -> CommandsResponse:
    approved = db.execute(
        select(Command)
        .where(Command.device_id == device.id, Command.status == "approved")
        .order_by(Command.created_at)
    ).scalars().all()

    out: list[CommandOut] = []
    now = datetime.now(timezone.utc)
    for cmd in approved:
        out.append(CommandOut(id=cmd.id, type=cmd.type, parameters=cmd.parameters))
        cmd.status = "sent"
        cmd.sent_at = now

    if approved:
        db.commit()
        logger.info("Dispatched %s command(s) to device_id=%s", len(approved), device.id)

    return CommandsResponse(commands=out)
