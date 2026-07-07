"""Report ingestion.

Takes a validated :class:`ReportRequest` and writes it across the relevant
tables in a single transaction: refreshes the device record, inserts a health
report, records any USB events, and upserts reported driver updates.
"""

from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.logging_config import get_logger
from app.models.device import Device
from app.models.driver_update import DriverUpdate
from app.models.health_report import HealthReport
from app.models.usb_event import UsbEvent
from app.schemas import ReportRequest

logger = get_logger(__name__)


def _parse_dt(value) -> datetime | None:
    """Parse an ISO-8601 string (optionally ending in 'Z') to aware datetime."""
    if not value:
        return None
    if isinstance(value, datetime):
        return value
    try:
        text = str(value).replace("Z", "+00:00")
        return datetime.fromisoformat(text)
    except ValueError:
        return None


def _refresh_device(db: Session, device: Device, report: ReportRequest) -> None:
    """Update the device's inventory fields and liveness from the report."""
    asset = report.asset
    if asset:
        device.logged_in_user = asset.logged_in_user or device.logged_in_user
        device.ip_address = asset.ip_address or device.ip_address
        device.mac_address = asset.mac_address or device.mac_address
        device.os_name = asset.os_name or device.os_name
        device.os_build = asset.os_build or device.os_build
        device.os_version = asset.os_version or device.os_version
        device.domain = asset.domain or device.domain
    if report.agent_version:
        device.agent_version = report.agent_version
    device.status = "online"
    device.last_seen = datetime.now(timezone.utc)


def _insert_health(db: Session, device: Device, report: ReportRequest) -> HealthReport:
    h = report.health
    record = HealthReport(
        device_id=device.id,
        reported_at=_parse_dt(report.reported_at),
        cpu_percent=getattr(h, "cpu_percent", None) if h else None,
        ram_percent=getattr(h, "ram_percent", None) if h else None,
        ram_total_gb=getattr(h, "ram_total_gb", None) if h else None,
        ram_used_gb=getattr(h, "ram_used_gb", None) if h else None,
        uptime_seconds=getattr(h, "uptime_seconds", None) if h else None,
        disks=report.disks,
        connectivity=report.connectivity,
        security=report.security,
        updates=report.updates,
        event_errors=report.event_errors,
        execution=report.execution,
    )
    db.add(record)
    return record


def _insert_usb_events(db: Session, device: Device, report: ReportRequest) -> int:
    count = 0
    for ev in report.usb_events or []:
        db.add(
            UsbEvent(
                device_id=device.id,
                usb_device_name=ev.usb_device_name,
                manufacturer=ev.manufacturer,
                vendor_id=ev.vendor_id,
                product_id=ev.product_id,
                serial_number=ev.serial_number,
                instance_id=ev.instance_id,
                connected_time=_parse_dt(ev.connected_time),
                disconnected_time=_parse_dt(ev.disconnected_time),
                logged_in_user=ev.logged_in_user,
            )
        )
        count += 1
    return count


def _upsert_driver_updates(db: Session, device: Device, report: ReportRequest) -> int:
    """Insert newly-reported driver updates; never overwrite in-progress ones."""
    count = 0
    for du in report.driver_updates or []:
        existing = None
        if du.update_id:
            existing = db.execute(
                select(DriverUpdate).where(
                    DriverUpdate.device_id == device.id,
                    DriverUpdate.update_id == du.update_id,
                )
            ).scalar_one_or_none()

        if existing is None:
            db.add(
                DriverUpdate(
                    device_id=device.id,
                    title=du.title,
                    driver_class=du.driver_class,
                    driver_manufacturer=du.driver_manufacturer,
                    driver_model=du.driver_model,
                    driver_ver_date=du.driver_ver_date,
                    update_id=du.update_id,
                    workflow_state="check",
                    requires_approval=bool(du.requires_approval),
                )
            )
            count += 1
        # If it already exists we leave its workflow_state alone - an operator
        # may have advanced it toward approval/installation already.
    return count


def ingest_report(db: Session, device: Device, report: ReportRequest) -> HealthReport:
    """Persist an entire report. Commits the transaction and returns the
    health report row that was created."""
    _refresh_device(db, device, report)
    health = _insert_health(db, device, report)
    usb_count = _insert_usb_events(db, device, report)
    drv_count = _upsert_driver_updates(db, device, report)

    db.commit()
    db.refresh(health)

    logger.info(
        "Ingested report from device_id=%s (usb_events=%s, new_driver_updates=%s)",
        device.id,
        usb_count,
        drv_count,
    )
    return health
