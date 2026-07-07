"""Command model - actions queued for an agent to execute.

Lifecycle:
    pending_approval -> approved -> sent -> completed / failed
                                         -> rejected (never dispatched)

Only ``approved`` commands are returned by GET /commands; dispatching marks them
``sent``. The agent's POST /ack moves them to ``completed`` or ``failed``.
Approval itself happens in a later (dashboard) module.
"""

from __future__ import annotations

from datetime import datetime

from sqlalchemy import JSON, DateTime, ForeignKey, Integer, String, Text
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base
from app.models.device import utcnow

# Command types the agent understands (mirrors the agent whitelist).
COMMAND_TYPES = (
    "temp_cleanup",
    "usb_storage_disable",
    "usb_storage_enable",
    "driver_install",
    "driver_rollback",
)

COMMAND_STATES = (
    "pending_approval",
    "approved",
    "sent",
    "completed",
    "failed",
    "rejected",
)


class Command(Base):
    __tablename__ = "commands"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    device_id: Mapped[int] = mapped_column(
        ForeignKey("devices.id", ondelete="CASCADE"), index=True, nullable=False
    )

    type: Mapped[str] = mapped_column(String(64), nullable=False)
    parameters: Mapped[dict | None] = mapped_column(JSON)

    status: Mapped[str] = mapped_column(String(32), default="pending_approval", nullable=False, index=True)
    approved_by: Mapped[str | None] = mapped_column(String(255))

    result_status: Mapped[str | None] = mapped_column(String(32))
    result_message: Mapped[str | None] = mapped_column(Text)
    result_data: Mapped[dict | None] = mapped_column(JSON)

    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    sent_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

    device = relationship("Device", back_populates="commands")
