"""Device model - the master record for each enrolled endpoint."""

from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import DateTime, Integer, String
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base


def utcnow() -> datetime:
    """Timezone-aware current UTC time (used as a default factory)."""
    return datetime.now(timezone.utc)


class Device(Base):
    """One row per enrolled Windows endpoint (the asset inventory record)."""

    __tablename__ = "devices"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    hostname: Mapped[str] = mapped_column(String(255), unique=True, index=True, nullable=False)

    # SHA-256 hash of the device token. The plaintext token is never stored.
    token_hash: Mapped[str] = mapped_column(String(64), unique=True, index=True, nullable=False)

    logged_in_user: Mapped[str | None] = mapped_column(String(255))
    ip_address: Mapped[str | None] = mapped_column(String(64))
    mac_address: Mapped[str | None] = mapped_column(String(32))
    os_name: Mapped[str | None] = mapped_column(String(128))
    os_build: Mapped[str | None] = mapped_column(String(64))
    os_version: Mapped[str | None] = mapped_column(String(64))
    domain: Mapped[str | None] = mapped_column(String(128))
    agent_version: Mapped[str | None] = mapped_column(String(32))

    status: Mapped[str] = mapped_column(String(16), default="online", nullable=False)

    first_seen: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    last_seen: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)

    # Relationships (cascade so removing a device cleans up its telemetry).
    health_reports = relationship("HealthReport", back_populates="device", cascade="all, delete-orphan")
    usb_events = relationship("UsbEvent", back_populates="device", cascade="all, delete-orphan")
    driver_updates = relationship("DriverUpdate", back_populates="device", cascade="all, delete-orphan")
    commands = relationship("Command", back_populates="device", cascade="all, delete-orphan")
