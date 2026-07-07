"""Server entry point.

This is the script PyInstaller freezes into the standalone .exe. It deliberately
passes the FastAPI *app object* (not an import string) to ``uvicorn.run`` because
import-string loading does not work reliably inside a frozen executable.

Run from source for development:
    python run_server.py

After packaging (see server.spec):
    EndpointServer.exe        # double-click or run as a Windows service
"""

from __future__ import annotations

import multiprocessing

import uvicorn

from app.config import settings
from app.database import init_db
from app.logging_config import configure_logging, get_logger
from app.main import app


def main() -> None:
    # Required so a frozen exe does not re-spawn itself on Windows.
    multiprocessing.freeze_support()

    configure_logging()
    logger = get_logger("startup")

    # Create tables up front so the very first request never races the schema.
    init_db()

    logger.info("Listening on https-capable host %s:%s", settings.host, settings.port)
    # No reload/workers: single-process is correct for a packaged exe.
    uvicorn.run(app, host=settings.host, port=settings.port, log_config=None)


if __name__ == "__main__":
    main()
