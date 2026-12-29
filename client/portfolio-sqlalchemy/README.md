# xq-db-portfolio-sqlalchemy

Generated [SQLAlchemy](https://www.sqlalchemy.org/) declarative models for the `portfolio` schema in [xq-db](https://github.com/ExperienceQuality/xq-db). Design: [`docs/adr/0002-python-db-client-sqlalchemy.md`](../../docs/adr/0002-python-db-client-sqlalchemy.md).

## Install

From a GitHub Release wheel/sdist, or from the **repo root** during development (uv workspace):

```bash
cd ../..   # xq-db root
uv sync --package xq-db-portfolio-sqlalchemy
# Async sessions:
uv sync --package xq-db-portfolio-sqlalchemy --extra asyncio
```

Runtime dependencies: `SQLAlchemy>=2.1,<3`, `psycopg>=3.3,<4`.

## Sync usage

```python
from decimal import Decimal, localcontext
from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session

from xq_db_portfolio_sqlalchemy import Asset, UnitTransaction

engine = create_engine("postgresql+psycopg://user:pass@localhost:5432/xq")

with Session(engine) as session:
    asset = Asset(
        owner_id="owner-1",
        code="ABC",
        name="Example",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset)
    session.flush()  # server default uuidv7() applies; do not set id=

    tx = UnitTransaction(
        asset_id=asset.id,
        direction="ADD",
        units=Decimal("10"),
        occurred_at=...,
    )
    # Never pass signed_units= on insert (generated column; see below).
    session.add(tx)
    session.commit()

with localcontext(prec=38):
    # Client-side numeric(38,18) math — default Decimal context is only 28 digits.
    ...
```

## Async usage

Install the `[asyncio]` extra (pulls `greenlet`). Use `postgresql+psycopg` with `create_async_engine` and `async_sessionmaker`:

```python
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

async_engine = create_async_engine("postgresql+psycopg://user:pass@localhost:5432/xq")
AsyncSession = async_sessionmaker(async_engine, expire_on_commit=False)

async with AsyncSession() as session:
    ...
```

## Inserts: omit `id` and `signed_units`

- **`id`:** UUID primary keys use the database default `uuidv7()`. Omit `id` on insert; read it after `flush()` or `commit()`.
- **`signed_units`:** `portfolio.unit_transaction.signed_units` is `GENERATED ALWAYS AS ... STORED`. Do **not** pass `signed_units` on insert. If you set it explicitly, PostgreSQL rejects the row with SQLSTATE **`428C9`** (`generated_always`). Generated model constructors may still accept the keyword; the database enforces the rule.

## `numeric(38,18)` and `Decimal`

Columns map to Python `decimal.Decimal` with full read precision. Python’s default `decimal` context uses **28** significant digits, so arithmetic on loaded values can round silently. For 38-digit work, use:

```python
from decimal import localcontext

with localcontext(prec=38):
    ...
```

## Catching SQLSTATEs

Append-only history tables, archived-asset guards, and balance checks raise PostgreSQL errors surfaced through SQLAlchemy (`sqlalchemy.exc.DBAPIError`) with a `psycopg` cause. Use `get_sqlstate` and the package constants:

```python
from sqlalchemy.exc import DBAPIError

from xq_db_portfolio_sqlalchemy import (
    SQLSTATE_APPEND_ONLY,
    SQLSTATE_ARCHIVED_ASSET,
    SQLSTATE_CHECK_VIOLATION,
    get_sqlstate,
)

try:
    session.execute(...)
    session.commit()
except DBAPIError as exc:
    state = get_sqlstate(exc)
    if state == SQLSTATE_APPEND_ONLY:
        ...
    elif state == SQLSTATE_ARCHIVED_ASSET:
        ...
    elif state == SQLSTATE_CHECK_VIOLATION:
        ...
```

| Constant | SQLSTATE | Meaning |
|----------|----------|---------|
| `SQLSTATE_APPEND_ONLY` | `55000` | Update/delete/truncate on append-only tables |
| `SQLSTATE_ARCHIVED_ASSET` | `XQ001` | Write to `unit_transaction` / `asset_price` for archived asset |
| `SQLSTATE_CHECK_VIOLATION` | `23514` | e.g. `asset_units_non_negative` after subtract |

## Regenerating models

Requires the throwaway CI database from `scripts/build-db.sh` (container `xq-db-ci`):

```bash
bash scripts/build-db.sh
bash scripts/codegen-sqlalchemy.sh
```

## Exports

`Base`, `Asset`, `AssetPrice`, `FxRate`, `UnitTransaction`, `Direction` (`Literal["ADD", "SUBTRACT"]`), SQLSTATE constants, and `get_sqlstate`.