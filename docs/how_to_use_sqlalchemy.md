# How to use xq-db Python clients (SQLAlchemy)

Consumer guide for the published `xq-db-portfolio-sqlalchemy` wheel. Design: [`adr/0002-python-db-client-sqlalchemy.md`](adr/0002-python-db-client-sqlalchemy.md).

The portfolio Python client is **runtime-approved where the `portfolio` schema is deployed** (tests and services). It is not a substitute for the **test-only** Java jOOQ jars ([`how_to_use.md`](how_to_use.md)). Neon production wiring for `portfolio` in xq-db (`migrate-prod.sh`, migrator secrets) is still deferred; today only `routine` and `exercise` are on Neon prod.

## What you get

| Artifact | Distribution | Import package |
|----------|--------------|----------------|
| Portfolio client | GitHub Release wheel/sdist `xq-db-portfolio-sqlalchemy` | `xq_db_portfolio_sqlalchemy` |

Each release ships generated SQLAlchemy declarative models for the `portfolio` schema, SQLSTATE helpers, and typed exports (`Asset`, `UnitTransaction`, …). Pin an **exact semver** (match the GitHub Release tag `xq-db-portfolio-sqlalchemy-v{version}`).

## Install

Download the `.whl` from the GitHub Release (for example [`xq-db-portfolio-sqlalchemy-v1.0.0`](https://github.com/ExperienceQuality/xq-db/releases/tag/xq-db-portfolio-sqlalchemy-v1.0.0)), then install in a venv:

```bash
python -m venv .venv
source .venv/bin/activate
pip install xq_db_portfolio_sqlalchemy-1.0.0-py3-none-any.whl
# Async sessions:
pip install 'SQLAlchemy[asyncio]>=2.1,<3'
```

Runtime dependencies: `SQLAlchemy>=2.1,<3`, `psycopg>=3.3,<4`. You own the connection or pool (`postgresql+psycopg://…`).

## Sync usage

```python
from datetime import datetime, timezone
from decimal import Decimal, localcontext

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session

from xq_db_portfolio_sqlalchemy import Asset, UnitTransaction

engine = create_engine(
    "postgresql+psycopg://portfolio_app:portfolio_app_test@localhost:5432/xq",
)

with Session(engine) as session:
    asset = Asset(
        owner_id="owner-1",
        code="ABC",
        name="Example",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset)
    session.flush()  # server default uuidv7(); do not set id=

    tx = UnitTransaction(
        asset_id=asset.id,
        direction="ADD",
        units=Decimal("10"),
        occurred_at=datetime.now(timezone.utc),
    )
    # Never pass signed_units= on insert (generated column).
    session.add(tx)
    session.commit()

    rows = session.scalars(select(Asset).limit(10)).all()

with localcontext(prec=38):
    # numeric(38,18) client-side math — default Decimal context is 28 digits.
    total = Decimal("1") + Decimal("0.1")
```

Tables are schema-qualified in model metadata (`portfolio.asset`, …), so queries resolve correctly even when `search_path` is not `portfolio`.

## Async usage

Install `SQLAlchemy[asyncio]` (or the package extra when developing from source). Use `create_async_engine` with the same `postgresql+psycopg` URL:

```python
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

async_engine = create_async_engine(
    "postgresql+psycopg://portfolio_app:portfolio_app_test@localhost:5432/xq",
)
AsyncSession = async_sessionmaker(async_engine, expire_on_commit=False)

async with AsyncSession() as session:
    ...
```

## Inserts: omit `id` and `signed_units`

- **`id`:** UUID primary keys use the database default `uuidv7()`. Omit `id` on insert; read it after `flush()` or `commit()`.
- **`signed_units`:** `portfolio.unit_transaction.signed_units` is `GENERATED ALWAYS AS … STORED`. Do **not** pass `signed_units` on insert. If you set it explicitly, PostgreSQL rejects the row with SQLSTATE **`428C9`** (`generated_always`). Generated model constructors may still accept the keyword; the database enforces the rule.

## `numeric(38,18)` and `Decimal`

Columns map to `decimal.Decimal` with full read precision. Python’s default `decimal` context uses **28** significant digits, so arithmetic on loaded values can round silently. For 38-digit work, use `decimal.localcontext(prec=38)` (see sync example).

## Catching SQLSTATEs

Append-only history tables, archived-asset guards, and balance checks raise PostgreSQL errors surfaced through SQLAlchemy (`sqlalchemy.exc.DBAPIError`) with a `psycopg` cause:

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
        # History table UPDATE/DELETE/TRUNCATE — SQLSTATE 55000
        ...
    elif state == SQLSTATE_ARCHIVED_ASSET:
        # Archived asset write — SQLSTATE XQ001
        ...
    elif state == SQLSTATE_CHECK_VIOLATION:
        # e.g. asset_units_non_negative after subtract — SQLSTATE 23514
        ...
```

| Constant | SQLSTATE | Meaning |
|----------|----------|---------|
| `SQLSTATE_APPEND_ONLY` | `55000` | Update/delete/truncate on append-only tables |
| `SQLSTATE_ARCHIVED_ASSET` | `XQ001` | Write to `unit_transaction` / `asset_price` for archived asset |
| `SQLSTATE_CHECK_VIOLATION` | `23514` | Check constraint (e.g. non-negative units) |

## Test database

**TEST ONLY — never production.** Connection settings for the GHCR migrated image: README [Test image (GHCR)](../README.md#test-image-ghcr). Typical app user: `portfolio_app` / `portfolio_app_test`, database `xq`.

## Pins and codegen

Published wheels do not embed image SHA pins in v1 (see ADR 0002 for parity direction). For reproducible tests, pin the GHCR image tag `ghcr.io/experiencequality/xq-db-postgres:18.7-<git-sha>` to the same xq-db `main` commit as the client release you install.