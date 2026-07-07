"""POST /report - receive a telemetry snapshot from an authenticated agent."""

from __future__ import annotations

from fastapi import APIRouter, Depends, Request
from fastapi.exceptions import RequestValidationError
from sqlalchemy.orm import Session

from app.api.deps import client_ip, get_current_device, get_db
from app.logging_config import get_logger
from app.models.device import Device
from app.schemas import ReportRequest, ReportResponse
from app.services.audit import write_audit
from app.services.ingest import ingest_report

router = APIRouter(tags=["agent"])
logger = get_logger(__name__)


@router.post("/report", response_model=ReportResponse)
def submit_report(
    payload: ReportRequest,
    request: Request,
    device: Device = Depends(get_current_device),
    db: Session = Depends(get_db),
) -> ReportResponse:

    logger.info("========== REPORT RECEIVED ==========")
    logger.info(payload.model_dump())
    
    health = ingest_report(db, device, payload)

    write_audit(
        db,
        actor="agent",
        action="report_received",
        device_id=device.id,
        detail=f"health_report_id={health.id}",
        source_ip=client_ip(request),
    )
    db.commit()

    return ReportResponse(report_id=health.id)
