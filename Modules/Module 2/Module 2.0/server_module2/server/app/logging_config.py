"""Centralized logging.

A single place that configures logging for the whole application: a rotating
file handler (so logs never fill the disk) plus console output. Every module
obtains its logger via :func:`get_logger`, giving consistent, timestamped,
structured output across the server.
"""

from __future__ import annotations

import logging
from logging.handlers import RotatingFileHandler

from app.config import settings

_LOG_FORMAT = "%(asctime)s | %(levelname)-7s | %(name)s | %(message)s"
_DATE_FORMAT = "%Y-%m-%d %H:%M:%S"

_configured = False


def configure_logging() -> None:
    """Set up root logging once. Safe to call multiple times."""
    global _configured
    if _configured:
        return

    log_file = settings.log_dir / "server.log"

    root = logging.getLogger()
    root.setLevel(settings.log_level)

    formatter = logging.Formatter(_LOG_FORMAT, datefmt=_DATE_FORMAT)

    # Rotating file handler: 5 MB per file, keep 10 backups.
    file_handler = RotatingFileHandler(
        log_file, maxBytes=5 * 1024 * 1024, backupCount=10, encoding="utf-8"
    )
    file_handler.setFormatter(formatter)

    console_handler = logging.StreamHandler()
    console_handler.setFormatter(formatter)

    # Replace any existing handlers to avoid duplicate lines on reload.
    root.handlers.clear()
    root.addHandler(file_handler)
    root.addHandler(console_handler)

    # Quiet down noisy third-party loggers.
    logging.getLogger("uvicorn.access").setLevel(logging.WARNING)

    _configured = True


def get_logger(name: str) -> logging.Logger:
    """Return a named logger, ensuring logging is configured first."""
    configure_logging()
    return logging.getLogger(name)
