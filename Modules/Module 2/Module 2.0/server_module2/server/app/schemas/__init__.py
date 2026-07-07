"""Pydantic request/response schemas for the four agent endpoints.

These validate the shape of data crossing the API boundary, separate from the
SQLAlchemy ORM models that define storage. Inbound report sections are kept
permissive (extra keys allowed) so the agent can evolve without breaking the
server with validation errors.
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, field_validator

# ----------------------------------------------------------------------------
# /register
# ----------------------------------------------------------------------------


class RegisterRequest(BaseModel):
    hostname: str = Field(..., min_length=1, max_length=255)
    os_name: str | None = None
    os_build: str | None = None
    os_version: str | None = None
    domain: str | None = None
    ip_address: str | None = None
    mac_address: str | None = None
    logged_in_user: str | None = None
    agent_version: str | None = None


class RegisterResponse(BaseModel):
    status: str = "ok"
    device_id: int
    device_token: str
    message: str = "Device registered successfully."


# ----------------------------------------------------------------------------
# /report
# ----------------------------------------------------------------------------


class _Permissive(BaseModel):
    """Base allowing unknown keys so the agent payload can grow safely."""

    model_config = ConfigDict(extra="allow")


class AssetIn(_Permissive):
    hostname: str | None = None
    logged_in_user: str | None = None
    ip_address: str | None = None
    mac_address: str | None = None
    os_name: str | None = None
    os_build: str | None = None
    os_version: str | None = None
    domain: str | None = None
    agent_version: str | None = None


class HealthIn(_Permissive):
    recorded_at: str | None = None
    cpu_percent: float | None = None
    ram_percent: float | None = None
    ram_total_gb: float | None = None
    ram_used_gb: float | None = None
    uptime_seconds: int | None = None


class UsbEventIn(_Permissive):
    usb_device_name: str | None = None
    manufacturer: str | None = None
    vendor_id: str | None = None
    product_id: str | None = None
    serial_number: str | None = None
    instance_id: str | None = None
    connected_time: str | None = None
    disconnected_time: str | None = None
    logged_in_user: str | None = None


class DriverUpdateIn(_Permissive):
    title: str | None = None
    driver_class: str | None = None
    driver_manufacturer: str | None = None
    driver_model: str | None = None
    driver_ver_date: str | None = None
    update_id: str | None = None
    workflow_state: str | None = "check"
    requires_approval: bool | None = True


class ReportRequest(_Permissive):
    """The combined telemetry snapshot posted by an agent."""

    reported_at: str | None = None
    agent_version: str | None = None
    asset: AssetIn | None = None
    health: HealthIn | None = None
    disks: list[dict[str, Any]] | None = None
    event_errors: list[dict[str, Any]] | None = None
    connectivity: dict[str, Any] | None = None
    security: dict[str, Any] | None = None
    updates: dict[str, Any] | None = None
    drivers: list[dict[str, Any]] | None = None
    driver_updates: list[DriverUpdateIn] | None = None
    usb_snapshot: list[dict[str, Any]] | None = None
    usb_events: list[UsbEventIn] | None = None
    execution: dict[str, Any] | None = None

    @field_validator(
        "disks",
        "event_errors",
        "drivers",
        "driver_updates",
        "usb_snapshot",
        "usb_events",
        mode="before",
    )
    @classmethod
    def _coerce_single_object_to_list(cls, v):
        """Tolerate agents whose JSON serializer collapsed an array into an object.

        Windows PowerShell 5.1's ConvertTo-Json renders a ONE-element array
        property as a JSON object ({...}) and an EMPTY array property as {} ,
        rather than [{...}] and []. Without this, a machine with exactly one disk
        or one USB event (and empty collections) fails validation with
        "Input should be a valid list". Runs BEFORE type validation:
          - empty dict {}      -> []            (collapsed empty array)
          - non-empty dict {..}-> [ {..} ]      (collapsed single-element array)
          - list               -> stray None items dropped (typed-list safety)
          - None               -> left as-is    (the field is Optional)
        """
        if v is None:
            return v
        if isinstance(v, dict):
            return [] if len(v) == 0 else [v]
        if isinstance(v, list):
            return [item for item in v if item is not None]
        return v


class ReportResponse(BaseModel):
    status: str = "ok"
    report_id: int


# ----------------------------------------------------------------------------
# /commands
# ----------------------------------------------------------------------------


class CommandOut(BaseModel):
    id: int
    type: str
    parameters: dict[str, Any] | None = None


class CommandsResponse(BaseModel):
    status: str = "ok"
    commands: list[CommandOut]


# ----------------------------------------------------------------------------
# /ack
# ----------------------------------------------------------------------------


class AckRequest(BaseModel):
    command_id: int
    status: str = Field(..., description="success | failed | skipped")
    message: str | None = None
    data: dict[str, Any] | None = None
    executed_at: datetime | None = None


class AckResponse(BaseModel):
    status: str = "ok"
