"""FastAPI application factory.

Wires the four agent routes together, configures logging, initializes the
database on startup, and exposes a single operational ``GET /health`` liveness
route (not a business API - just so a Windows service can confirm the server is
running).
"""

from __future__ import annotations

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from app.api.routes import ack, commands, register, report
from app.config import settings
from app.database import init_db
from app.logging_config import get_logger

logger = get_logger(__name__)


def create_app() -> FastAPI:
    app = FastAPI(title=settings.service_name, version=settings.version)

    @app.exception_handler(RequestValidationError)
    async def _log_validation_errors(request: Request, exc: RequestValidationError):
        """Log the precise cause of every 422 (field location, error, and body).

        FastAPI's default 422 handler returns the detail but logs nothing, which
        is why the server previously showed only 'POST /report 422' with no
        reason. exc.errors() gives the exact 'loc' (e.g. ('body','disks')) and
        message; exc.body is the payload that arrived.
        """
        logger.error(
            "422 Unprocessable on %s %s | errors=%s | body=%s",
            request.method, request.url.path, exc.errors(), exc.body,
        )
        return JSONResponse(status_code=422, content={"detail": exc.errors()})

    @app.on_event("startup")
    def _startup() -> None:
        init_db()
        logger.info(
            "%s v%s started. Database: %s",
            settings.service_name, settings.version, settings.db_path,
        )

    @app.get("/health", tags=["operational"])
    def health() -> dict:
        """Liveness probe for service monitors."""
        return {"status": "ok", "service": settings.service_name, "version": settings.version}

    # The four agent endpoints.
    app.include_router(register.router)
    app.include_router(report.router)
    app.include_router(commands.router)
    app.include_router(ack.router)

    return app


# Module-level app object (used by run_server.py; passed to uvicorn directly).
app = create_app()
