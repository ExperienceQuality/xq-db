"""SQLSTATE helpers for PostgreSQL errors surfaced through SQLAlchemy/psycopg."""

from __future__ import annotations

from typing import Any

SQLSTATE_APPEND_ONLY = "55000"
SQLSTATE_ARCHIVED_ASSET = "XQ001"
SQLSTATE_CHECK_VIOLATION = "23514"


def get_sqlstate(exc: BaseException) -> str | None:
    """Return the PostgreSQL SQLSTATE from a driver or SQLAlchemy-wrapped exception."""
    orig: Any = getattr(exc, "orig", None)
    if orig is None:
        return None
    sqlstate = getattr(orig, "sqlstate", None)
    if sqlstate is None:
        return None
    return str(sqlstate)