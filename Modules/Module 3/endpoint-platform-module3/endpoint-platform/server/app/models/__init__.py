"""ORM models package.

Importing this package registers every model with ``Base.metadata`` so that
``init_db`` can create all tables in one call.
"""

from app.models.audit_log import AuditLog
from app.models.command import Command
from app.models.device import Device
from app.models.driver_update import DriverUpdate
from app.models.health_report import HealthReport
from app.models.usb_event import UsbEvent

__all__ = [
    "Device",
    "HealthReport",
    "UsbEvent",
    "DriverUpdate",
    "AuditLog",
    "Command",
]
