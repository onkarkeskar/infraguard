"""Database engine, session factory, and schema initialization.

Uses SQLite via SQLAlchemy. SQLite is enabled in WAL (Write-Ahead Logging) mode
so that many agents can submit reports concurrently without blocking each other -
important once the fleet grows beyond a handful of machines.
"""

from __future__ import annotations

from sqlalchemy import create_engine, event
from sqlalchemy.engine import Engine
from sqlalchemy.orm import DeclarativeBase, sessionmaker

from app.config import settings


class Base(DeclarativeBase):
    """Base class for all ORM models."""


# check_same_thread=False is required because FastAPI may use the connection
# from worker threads. WAL mode is set per-connection below.
engine = create_engine(
    settings.database_url,
    connect_args={"check_same_thread": False},
    future=True,
)

SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False, future=True)


@event.listens_for(Engine, "connect")
def _set_sqlite_pragmas(dbapi_connection, _connection_record) -> None:
    """Enable WAL mode and sensible durability/perf pragmas on each connection."""
    cursor = dbapi_connection.cursor()
    cursor.execute("PRAGMA journal_mode=WAL;")
    cursor.execute("PRAGMA synchronous=NORMAL;")
    cursor.execute("PRAGMA foreign_keys=ON;")
    cursor.close()


def _apply_additive_migrations() -> None:
    """Safely add columns introduced after the first release.

    SQLAlchemy's create_all never ALTERs existing tables, so when a new nullable
    column is added to a model we add it here too. This is idempotent: it checks
    whether the column already exists before adding it, and is safe to run on
    every startup. (Integration added devices.mac_address.)
    """
    from sqlalchemy import text

    additive = {
        "devices": [("mac_address", "VARCHAR(32)")],
    }
    with engine.begin() as conn:
        for table, columns in additive.items():
            existing = {row[1] for row in conn.exec_driver_sql(f"PRAGMA table_info({table})")}
            for name, ddl in columns:
                if name not in existing:
                    conn.exec_driver_sql(f"ALTER TABLE {table} ADD COLUMN {name} {ddl}")


def init_db() -> None:
    """Create all tables if they do not yet exist, then apply additive migrations."""
    # Import models so they register with Base.metadata before create_all.
    from app import models  # noqa: F401  (side-effect import)

    Base.metadata.create_all(bind=engine)
    _apply_additive_migrations()
