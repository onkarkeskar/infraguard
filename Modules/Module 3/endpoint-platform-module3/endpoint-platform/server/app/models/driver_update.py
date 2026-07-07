"""DriverUpdate model - tracks the driver workflow per device.

Lifecycle (no automatic installation ever happens):
    check -> pending_approval -> approved -> installing
          -> success / failed -> rollback_ready -> rolled_back

The agent reports available updates in the ``check`` state. An operator advances
them through approval in a later module; installation only happens when an
approved command is issued.
"""

from __future__ import annotations

from datetime import datetime

from sqlalchemy import Boolean, DateTime, ForeignKey, Integer, String, Text, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base
from app.models.device import utcnow

# Allowed workflow states (kept here as the single source of truth).
WORKFLOW_STATES = (
    "check",
    "pending_approval",
    "approved",
    "installing",
    "success",
    "failed",
    "rollback_ready",
    "rolled_back",
)


class DriverUpdate(Base):
    __tablename__ = "driver_updates"
    # One row per (device, update_id) so repeated reports update, not duplicate.
    __table_args__ = (
        UniqueConstraint("device_id", "update_id", name="uq_driver_device_update"),
    )

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    device_id: Mapped[int] = mapped_column(
        ForeignKey("devices.id", ondelete="CASCADE"), index=True, nullable=False
    )

    title: Mapped[str | None] = mapped_column(String(512))
    driver_class: Mapped[str | None] = mapped_column(String(128))
    driver_manufacturer: Mapped[str | None] = mapped_column(String(255))
    driver_model: Mapped[str | None] = mapped_column(String(255))
    driver_ver_date: Mapped[str | None] = mapped_column(String(32))
    update_id: Mapped[str | None] = mapped_column(String(128), index=True)

    workflow_state: Mapped[str] = mapped_column(String(32), default="check", nullable=False)
    requires_approval: Mapped[bool] = mapped_column(Boolean, default=True)
    rollback_ref: Mapped[str | None] = mapped_column(String(512))
    message: Mapped[str | None] = mapped_column(Text)

    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, onupdate=utcnow)

    device = relationship("Device", back_populates="driver_updates")
