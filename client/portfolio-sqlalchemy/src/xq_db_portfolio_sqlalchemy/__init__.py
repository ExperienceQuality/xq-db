"""Portfolio schema SQLAlchemy models (xq-db)."""

from __future__ import annotations

from typing import Literal

from xq_db_portfolio_sqlalchemy.errors import (
    SQLSTATE_APPEND_ONLY,
    SQLSTATE_ARCHIVED_ASSET,
    SQLSTATE_CHECK_VIOLATION,
    get_sqlstate,
)
from xq_db_portfolio_sqlalchemy.models import (
    Asset,
    AssetPrice,
    Base,
    FxRate,
    UnitTransaction,
)

Direction = Literal["ADD", "SUBTRACT"]

__all__ = [
    "Asset",
    "AssetPrice",
    "Base",
    "Direction",
    "FxRate",
    "SQLSTATE_APPEND_ONLY",
    "SQLSTATE_ARCHIVED_ASSET",
    "SQLSTATE_CHECK_VIOLATION",
    "UnitTransaction",
    "get_sqlstate",
]