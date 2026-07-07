"""Application settings and path resolution.

Designed to behave correctly whether the server runs from source (development)
or as a single PyInstaller-frozen .exe (production). All runtime data - the
SQLite database, logs, and an optional config file - lives under a stable,
machine-wide directory so the installer does not have to configure anything.

Configuration precedence (highest first):
    1. Environment variables (ENDPOINT_SERVER_*)
    2. server-config.json placed next to the executable / project root
    3. Built-in defaults
"""

from __future__ import annotations

import json
import os
import sys
from dataclasses import dataclass, field
from pathlib import Path

# Default machine-wide data location on Windows. ProgramData is writable by
# services and survives user logoff. On non-Windows (dev) we fall back to a
# local folder so the project still runs for testing.
if os.name == "nt":
    _DEFAULT_DATA_DIR = Path(os.environ.get("ProgramData", r"C:\ProgramData")) / "EndpointServer"
else:
    _DEFAULT_DATA_DIR = Path.home() / ".endpoint-server"


def get_base_dir() -> Path:
    """Return the directory the application is running from.

    When frozen by PyInstaller, ``sys.executable`` is the .exe; otherwise we use
    the project root (two levels up from this file).
    """
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent.parent


def _load_config_file(base_dir: Path) -> dict:
    """Load server-config.json from next to the exe, if present."""
    config_path = base_dir / "server-config.json"
    if config_path.is_file():
        try:
            return json.loads(config_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            # A malformed config must not crash startup; defaults will apply.
            return {}
    return {}


def _env(name: str, default: str | None = None) -> str | None:
    return os.environ.get(f"ENDPOINT_SERVER_{name}", default)


@dataclass(frozen=True)
class Settings:
    """Resolved, read-only application settings."""

    service_name: str = "Endpoint Management Server"
    version: str = "1.0.0"

    host: str = "0.0.0.0"
    port: int = 8443

    data_dir: Path = field(default=_DEFAULT_DATA_DIR)
    db_path: Path = field(default=_DEFAULT_DATA_DIR / "data" / "endpoint.db")
    log_dir: Path = field(default=_DEFAULT_DATA_DIR / "logs")
    log_level: str = "INFO"

    # Optional shared secret required on /register. Empty string disables the
    # check. Recommended in production; the installer can generate and set it.
    enrollment_secret: str = ""

    @property
    def database_url(self) -> str:
        return f"sqlite:///{self.db_path}"


def load_settings() -> Settings:
    """Build the Settings object from defaults, config file, and environment."""
    base_dir = get_base_dir()
    file_cfg = _load_config_file(base_dir)

    data_dir = Path(
        _env("DATA_DIR") or file_cfg.get("data_dir") or _DEFAULT_DATA_DIR
    )

    db_path = Path(
        _env("DB_PATH") or file_cfg.get("db_path") or (data_dir / "data" / "endpoint.db")
    )
    log_dir = Path(
        _env("LOG_DIR") or file_cfg.get("log_dir") or (data_dir / "logs")
    )

    settings = Settings(
        host=_env("HOST") or file_cfg.get("host", "0.0.0.0"),
        port=int(_env("PORT") or file_cfg.get("port", 8443)),
        data_dir=data_dir,
        db_path=db_path,
        log_dir=log_dir,
        log_level=(_env("LOG_LEVEL") or file_cfg.get("log_level", "INFO")).upper(),
        enrollment_secret=_env("ENROLLMENT_SECRET") or file_cfg.get("enrollment_secret", ""),
    )

    # Ensure runtime directories exist.
    settings.db_path.parent.mkdir(parents=True, exist_ok=True)
    settings.log_dir.mkdir(parents=True, exist_ok=True)
    return settings


# A single shared instance used across the app.
settings = load_settings()
