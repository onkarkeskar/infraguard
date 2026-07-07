"""HealthReport model - one row per telemetry snapshot from an agent.

Scalar health metrics get their own columns for easy querying; the richer nested
sections (disks, connectivity, security, updates, event errors, and the agent's
execution log) are stored as JSON so the dashboard can render them later without
needing extra tables in this MVP.
"""

from __future__ import annotations

from datetime import datetime

from sqlalchemy import JSON, DateTime, Float, ForeignKey, Integer
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base
from app.models.device import utcnow


class HealthReport(Base):
    __tablename__ = "health_reports"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    device_id: Mapped[int] = mapped_column(
        ForeignKey("devices.id", ondelete="CASCADE"), index=True, nullable=False
    )

    reported_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, index=True)

    # Scalar health metrics.
    cpu_percent: Mapped[float | None] = mapped_column(Float)
    ram_percent: Mapped[float | None] = mapped_column(Float)
    ram_total_gb: Mapped[float | None] = mapped_column(Float)
    ram_used_gb: Mapped[float | None] = mapped_column(Float)
    uptime_seconds: Mapped[int | None] = mapped_column(Integer)

    # Nested sections stored as JSON (SQLite stores these as TEXT).
    disks: Mapped[dict | list | None] = mapped_column(JSON)
    connectivity: Mapped[dict | None] = mapped_column(JSON)
    security: Mapped[dict | None] = mapped_column(JSON)
    updates: Mapped[dict | None] = mapped_column(JSON)
    event_errors: Mapped[list | None] = mapped_column(JSON)
    execution: Mapped[dict | None] = mapped_column(JSON)

    device = relationship("Device", back_populates="health_reports")
