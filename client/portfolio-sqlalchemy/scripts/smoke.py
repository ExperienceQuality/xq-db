#!/usr/bin/env python3
"""Live smoke test against xq-db-ci (portfolio_app). Run after `uv sync`."""

from __future__ import annotations

import argparse
import asyncio
import sys
import time
from datetime import datetime, timezone
from decimal import Decimal
from uuid import UUID

from sqlalchemy import create_engine, delete, select, update
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine
from sqlalchemy.orm import Session, sessionmaker

from xq_db_portfolio_sqlalchemy import (
    Asset,
    AssetPrice,
    FxRate,
    SQLSTATE_APPEND_ONLY,
    SQLSTATE_ARCHIVED_ASSET,
    SQLSTATE_CHECK_VIOLATION,
    UnitTransaction,
    get_sqlstate,
)

SQLSTATE_GENERATED_ALWAYS = "428C9"

APP_URL = "postgresql+psycopg://portfolio_app:portfolio_app_test@127.0.0.1:5432/xq"
POSTGRES_URL = "postgresql+psycopg://postgres:ci@127.0.0.1:5432/xq"

UNITS_38 = Decimal("12345678901234567890.123456789012345678")


def _fail(message: str) -> None:
    print(f"smoke: FAIL {message}", file=sys.stderr)
    raise SystemExit(1)


def _assert(condition: bool, message: str) -> None:
    if not condition:
        _fail(message)


def _assert_sqlstate(exc: BaseException, expected: str, label: str) -> None:
    state = get_sqlstate(exc)
    if state != expected:
        _fail(f"{label}: expected SQLSTATE {expected}, got {state!r} ({exc!r})")


def _ids() -> tuple[str, str]:
    tick = str(int(time.time() * 1000))
    return f"smoke-{tick}", tick


def _run_body(session: Session) -> None:
    owner_id, suffix = _ids()

    asset = Asset(
        owner_id=owner_id,
        code=f"SMK{suffix}"[:32],
        name="Smoke asset",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset)
    session.flush()
    _assert(asset.id is not None and asset.id.version == 7, "asset insert must yield uuidv7")

    occurred_at = datetime(2021, 3, 1, 8, 0, 0, 123000, tzinfo=timezone.utc)
    tx = UnitTransaction(
        asset_id=asset.id,
        direction="ADD",
        units=UNITS_38,
        occurred_at=occurred_at,
    )
    session.add(tx)
    session.flush()
    session.refresh(tx)
    _assert(tx.units == UNITS_38, f"units precision: expected {UNITS_38}, got {tx.units}")
    _assert(
        tx.signed_units == UNITS_38,
        f"signed_units precision: expected {UNITS_38}, got {tx.signed_units}",
    )
    session.commit()

    bad_tx = UnitTransaction(
        asset_id=asset.id,
        direction="ADD",
        units=Decimal("1"),
        occurred_at=datetime(2021, 3, 2, tzinfo=timezone.utc),
        signed_units=Decimal("1"),
    )
    session.add(bad_tx)
    try:
        session.flush()
        _fail("explicit signed_units insert should raise SQLSTATE 428C9")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_GENERATED_ALWAYS, "explicit signed_units")
        session.rollback()

    session.add(
        AssetPrice(
            asset_id=asset.id,
            effective_at=datetime(2020, 1, 2, tzinfo=timezone.utc),
            price=Decimal("1"),
        )
    )
    session.add(
        FxRate(
            owner_id=owner_id,
            from_currency="USD",
            to_currency="EUR",
            effective_at=datetime(2020, 6, 15, 12, 34, 56, 789000, tzinfo=timezone.utc),
            rate=UNITS_38,
        )
    )
    session.flush()
    session.commit()

    new_recorded = datetime(2099, 1, 1, tzinfo=timezone.utc)
    append_only_cases: list[tuple[str, object]] = [
        (
            "unit_transaction UPDATE",
            update(UnitTransaction)
            .where(UnitTransaction.asset_id == asset.id)
            .values(recorded_at=new_recorded),
        ),
        (
            "unit_transaction DELETE",
            delete(UnitTransaction).where(UnitTransaction.asset_id == asset.id),
        ),
        (
            "asset_price UPDATE",
            update(AssetPrice).where(AssetPrice.asset_id == asset.id).values(price=Decimal("2")),
        ),
        (
            "asset_price DELETE",
            delete(AssetPrice).where(AssetPrice.asset_id == asset.id),
        ),
        (
            "fx_rate UPDATE",
            update(FxRate).where(FxRate.owner_id == owner_id).values(rate=Decimal("1.2")),
        ),
        ("fx_rate DELETE", delete(FxRate).where(FxRate.owner_id == owner_id)),
    ]
    for label, stmt in append_only_cases:
        try:
            session.execute(stmt)  # type: ignore[arg-type]
            session.flush()
            _fail(f"{label} should raise append-only SQLSTATE")
        except DBAPIError as exc:
            _assert_sqlstate(exc, SQLSTATE_APPEND_ONLY, label)
            session.rollback()

    session.execute(update(Asset).where(Asset.id == asset.id).values(archived_at=datetime.now(tz=timezone.utc)))
    session.flush()
    session.commit()

    session.add(
        UnitTransaction(
            asset_id=asset.id,
            direction="ADD",
            units=Decimal("1"),
            occurred_at=datetime(2022, 1, 1, tzinfo=timezone.utc),
        )
    )
    try:
        session.flush()
        _fail("unit_transaction on archived asset should raise XQ001")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_ARCHIVED_ASSET, "archived unit_transaction")
        session.rollback()

    session.add(
        AssetPrice(
            asset_id=asset.id,
            effective_at=datetime(2022, 6, 1, tzinfo=timezone.utc),
            price=Decimal("2"),
        )
    )
    try:
        session.flush()
        _fail("asset_price on archived asset should raise XQ001")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_ARCHIVED_ASSET, "archived asset_price")
        session.rollback()

    asset2 = Asset(
        owner_id=owner_id,
        code=f"SM2{suffix}"[:32],
        name="Smoke asset 2",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset2)
    session.flush()
    session.add(
        UnitTransaction(
            asset_id=asset2.id,
            direction="ADD",
            units=Decimal("3"),
            occurred_at=datetime(2023, 1, 1, tzinfo=timezone.utc),
        )
    )
    session.flush()
    session.add(
        UnitTransaction(
            asset_id=asset2.id,
            direction="SUBTRACT",
            units=Decimal("100"),
            occurred_at=datetime(2023, 1, 2, tzinfo=timezone.utc),
        )
    )
    try:
        session.flush()
        _fail("negative balance SUBTRACT should raise check violation SQLSTATE")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_CHECK_VIOLATION, "negative balance SUBTRACT")
        session.rollback()


async def _run_body_async(session: AsyncSession) -> None:
    owner_id, suffix = _ids()

    asset = Asset(
        owner_id=owner_id,
        code=f"SMK{suffix}"[:32],
        name="Smoke asset",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset)
    await session.flush()
    _assert(asset.id is not None and asset.id.version == 7, "asset insert must yield uuidv7")
    asset_id = asset.id

    occurred_at = datetime(2021, 3, 1, 8, 0, 0, 123000, tzinfo=timezone.utc)
    tx = UnitTransaction(
        asset_id=asset_id,
        direction="ADD",
        units=UNITS_38,
        occurred_at=occurred_at,
    )
    session.add(tx)
    await session.flush()
    await session.refresh(tx)
    _assert(tx.units == UNITS_38, f"units precision: expected {UNITS_38}, got {tx.units}")
    _assert(
        tx.signed_units == UNITS_38,
        f"signed_units precision: expected {UNITS_38}, got {tx.signed_units}",
    )
    await session.commit()

    bad_tx = UnitTransaction(
        asset_id=asset_id,
        direction="ADD",
        units=Decimal("1"),
        occurred_at=datetime(2021, 3, 2, tzinfo=timezone.utc),
        signed_units=Decimal("1"),
    )
    session.add(bad_tx)
    try:
        await session.flush()
        _fail("explicit signed_units insert should raise SQLSTATE 428C9")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_GENERATED_ALWAYS, "explicit signed_units")
        await session.rollback()

    session.add(
        AssetPrice(
            asset_id=asset_id,
            effective_at=datetime(2020, 1, 2, tzinfo=timezone.utc),
            price=Decimal("1"),
        )
    )
    session.add(
        FxRate(
            owner_id=owner_id,
            from_currency="USD",
            to_currency="EUR",
            effective_at=datetime(2020, 6, 15, 12, 34, 56, 789000, tzinfo=timezone.utc),
            rate=UNITS_38,
        )
    )
    await session.flush()
    await session.commit()

    new_recorded = datetime(2099, 1, 1, tzinfo=timezone.utc)
    append_only_cases: list[tuple[str, object]] = [
        (
            "unit_transaction UPDATE",
            update(UnitTransaction)
            .where(UnitTransaction.asset_id == asset_id)
            .values(recorded_at=new_recorded),
        ),
        (
            "unit_transaction DELETE",
            delete(UnitTransaction).where(UnitTransaction.asset_id == asset_id),
        ),
        (
            "asset_price UPDATE",
            update(AssetPrice).where(AssetPrice.asset_id == asset_id).values(price=Decimal("2")),
        ),
        (
            "asset_price DELETE",
            delete(AssetPrice).where(AssetPrice.asset_id == asset_id),
        ),
        (
            "fx_rate UPDATE",
            update(FxRate).where(FxRate.owner_id == owner_id).values(rate=Decimal("1.2")),
        ),
        ("fx_rate DELETE", delete(FxRate).where(FxRate.owner_id == owner_id)),
    ]
    for label, stmt in append_only_cases:
        try:
            await session.execute(stmt)  # type: ignore[arg-type]
            await session.flush()
            _fail(f"{label} should raise append-only SQLSTATE")
        except DBAPIError as exc:
            _assert_sqlstate(exc, SQLSTATE_APPEND_ONLY, label)
            await session.rollback()

    await session.execute(
        update(Asset).where(Asset.id == asset_id).values(archived_at=datetime.now(tz=timezone.utc))
    )
    await session.flush()
    await session.commit()

    session.add(
        UnitTransaction(
            asset_id=asset_id,
            direction="ADD",
            units=Decimal("1"),
            occurred_at=datetime(2022, 1, 1, tzinfo=timezone.utc),
        )
    )
    try:
        await session.flush()
        _fail("unit_transaction on archived asset should raise XQ001")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_ARCHIVED_ASSET, "archived unit_transaction")
        await session.rollback()

    session.add(
        AssetPrice(
            asset_id=asset_id,
            effective_at=datetime(2022, 6, 1, tzinfo=timezone.utc),
            price=Decimal("2"),
        )
    )
    try:
        await session.flush()
        _fail("asset_price on archived asset should raise XQ001")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_ARCHIVED_ASSET, "archived asset_price")
        await session.rollback()

    asset2 = Asset(
        owner_id=owner_id,
        code=f"SM2{suffix}"[:32],
        name="Smoke asset 2",
        asset_type="STOCK",
        currency="USD",
    )
    session.add(asset2)
    await session.flush()
    asset2_id = asset2.id
    session.add(
        UnitTransaction(
            asset_id=asset2_id,
            direction="ADD",
            units=Decimal("3"),
            occurred_at=datetime(2023, 1, 1, tzinfo=timezone.utc),
        )
    )
    await session.flush()
    session.add(
        UnitTransaction(
            asset_id=asset2_id,
            direction="SUBTRACT",
            units=Decimal("100"),
            occurred_at=datetime(2023, 1, 2, tzinfo=timezone.utc),
        )
    )
    try:
        await session.flush()
        _fail("negative balance SUBTRACT should raise check violation SQLSTATE")
    except DBAPIError as exc:
        _assert_sqlstate(exc, SQLSTATE_CHECK_VIOLATION, "negative balance SUBTRACT")
        await session.rollback()


def _postgres_schema_smoke_sync() -> None:
    engine = create_engine(POSTGRES_URL, connect_args={"options": "-c search_path=public"})
    try:
        with Session(engine) as session:
            row = session.execute(select(Asset.id).limit(1)).first()
            _assert(row is not None, "postgres search_path=public: portfolio.asset select returned no rows")
            _assert(isinstance(row[0], UUID), "asset id column type")
    finally:
        engine.dispose()


async def _postgres_schema_smoke_async() -> None:
    engine = create_async_engine(POSTGRES_URL, connect_args={"options": "-c search_path=public"})
    try:
        async with AsyncSession(engine, expire_on_commit=False) as session:
            result = await session.execute(select(Asset.id).limit(1))
            row = result.first()
            _assert(row is not None, "postgres search_path=public: portfolio.asset select returned no rows")
            _assert(isinstance(row[0], UUID), "asset id column type")
    finally:
        await engine.dispose()


def run_sync() -> None:
    engine = create_engine(APP_URL)
    try:
        with sessionmaker(engine, expire_on_commit=False)() as session:
            _run_body(session)
    finally:
        engine.dispose()
    _postgres_schema_smoke_sync()
    print("smoke: PASS (sync)")


async def run_async() -> None:
    engine = create_async_engine(APP_URL)
    try:
        factory = async_sessionmaker(engine, expire_on_commit=False)
        async with factory() as session:
            await _run_body_async(session)
    finally:
        await engine.dispose()
    await _postgres_schema_smoke_async()
    print("smoke: PASS (async)")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        choices=("sync", "async", "both"),
        default="both",
        help="Run sync session tests, async session tests, or both (default).",
    )
    args = parser.parse_args()

    if args.mode in ("sync", "both"):
        run_sync()
    if args.mode in ("async", "both"):
        asyncio.run(run_async())


if __name__ == "__main__":
    main()