"""UsbEvent model - the USB audit trail (connect/disconnect records)."""

from __future__ import annotations

from datetime import datetime

from sqlalchemy import DateTime, ForeignKey, Integer, String
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base
from app.models.device import utcnow


class UsbEvent(Base):
    __tablename__ = "usb_events"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    device_id: Mapped[int] = mapped_column(
        ForeignKey("devices.id", ondelete="CASCADE"), index=True, nullable=False
    )

    usb_device_name: Mapped[str | None] = mapped_column(String(255))
    manufacturer: Mapped[str | None] = mapped_column(String(255))
    vendor_id: Mapped[str | None] = mapped_column(String(8))
    product_id: Mapped[str | None] = mapped_column(String(8))
    serial_number: Mapped[str | None] = mapped_column(String(128), index=True)
    instance_id: Mapped[str | None] = mapped_column(String(512))

    connected_time: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    disconnected_time: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    logged_in_user: Mapped[str | None] = mapped_column(String(255))

    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, index=True)

    device = relationship("Device", back_populates="usb_events")
