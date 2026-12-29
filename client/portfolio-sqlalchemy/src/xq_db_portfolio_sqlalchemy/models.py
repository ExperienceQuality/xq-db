from typing import Optional
import datetime
import decimal
import uuid

from sqlalchemy import CheckConstraint, Computed, ForeignKeyConstraint, Index, Numeric, PrimaryKeyConstraint, String, Uuid, text
from sqlalchemy.dialects.postgresql import TIMESTAMP
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship

class Base(DeclarativeBase):
    pass


class Asset(Base):
    __tablename__ = 'asset'
    __table_args__ = (
        CheckConstraint("asset_type::text ~ '^[A-Z][A-Z0-9_]{0,31}$'::text", name='asset_type_slug'),
        CheckConstraint("code::text ~ '^\\S(.*\\S)?$'::text AND code::text = upper(code::text)", name='asset_code_normalized'),
        CheckConstraint("currency::text ~ '^[A-Z]{3,6}$'::text", name='asset_currency_code'),
        CheckConstraint('length(btrim(owner_id::text)) > 0', name='asset_owner_not_blank'),
        CheckConstraint("name::text ~ '^\\S(.*\\S)?$'::text", name='asset_name_normalized'),
        CheckConstraint('units >= 0::numeric', name='asset_units_non_negative'),
        PrimaryKeyConstraint('id', name='asset_pkey'),
        Index('asset_owner_code_active_uq', 'owner_id', 'code', postgresql_where='(archived_at IS NULL)', unique=True),
        {'schema': 'portfolio'}
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, server_default=text('uuidv7()'))
    owner_id: Mapped[str] = mapped_column(String(255), nullable=False)
    code: Mapped[str] = mapped_column(String(32), nullable=False)
    name: Mapped[str] = mapped_column(String(120), nullable=False)
    asset_type: Mapped[str] = mapped_column(String(32), nullable=False)
    currency: Mapped[str] = mapped_column(String(6), nullable=False)
    units: Mapped[decimal.Decimal] = mapped_column(Numeric(38, 18), nullable=False, server_default=text('0'))
    created_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False, server_default=text('now()'))
    updated_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False, server_default=text('now()'))
    archived_at: Mapped[Optional[datetime.datetime]] = mapped_column(TIMESTAMP(True, 3))

    asset_price: Mapped[list['AssetPrice']] = relationship('AssetPrice', back_populates='asset')
    unit_transaction: Mapped[list['UnitTransaction']] = relationship('UnitTransaction', back_populates='asset')


class FxRate(Base):
    __tablename__ = 'fx_rate'
    __table_args__ = (
        CheckConstraint('from_currency::text <> to_currency::text', name='fx_rate_distinct_pair'),
        CheckConstraint("from_currency::text ~ '^[A-Z]{3,6}$'::text", name='fx_rate_from_code'),
        CheckConstraint('rate > 0::numeric', name='fx_rate_positive'),
        CheckConstraint("to_currency::text ~ '^[A-Z]{3,6}$'::text", name='fx_rate_to_code'),
        PrimaryKeyConstraint('owner_id', 'from_currency', 'to_currency', 'effective_at', name='fx_rate_pk'),
        {'schema': 'portfolio'}
    )

    owner_id: Mapped[str] = mapped_column(String(255), primary_key=True)
    from_currency: Mapped[str] = mapped_column(String(6), primary_key=True)
    to_currency: Mapped[str] = mapped_column(String(6), primary_key=True)
    effective_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), primary_key=True)
    rate: Mapped[decimal.Decimal] = mapped_column(Numeric(38, 18), nullable=False)
    recorded_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False, server_default=text('now()'))


class AssetPrice(Base):
    __tablename__ = 'asset_price'
    __table_args__ = (
        CheckConstraint('price >= 0::numeric', name='asset_price_non_negative'),
        ForeignKeyConstraint(['asset_id'], ['portfolio.asset.id'], ondelete='RESTRICT', name='asset_price_asset_id_fkey'),
        PrimaryKeyConstraint('asset_id', 'effective_at', name='asset_price_pk'),
        {'schema': 'portfolio'}
    )

    asset_id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True)
    effective_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), primary_key=True)
    price: Mapped[decimal.Decimal] = mapped_column(Numeric(38, 18), nullable=False)
    recorded_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False, server_default=text('now()'))

    asset: Mapped['Asset'] = relationship('Asset', back_populates='asset_price')


class UnitTransaction(Base):
    __tablename__ = 'unit_transaction'
    __table_args__ = (
        CheckConstraint("direction::text = ANY (ARRAY['ADD'::character varying, 'SUBTRACT'::character varying]::text[])", name='unit_transaction_direction'),
        CheckConstraint('units > 0::numeric', name='unit_transaction_units_positive'),
        ForeignKeyConstraint(['asset_id'], ['portfolio.asset.id'], ondelete='RESTRICT', name='unit_transaction_asset_id_fkey'),
        PrimaryKeyConstraint('id', name='unit_transaction_pkey'),
        Index('unit_transaction_asset_occurred_idx', 'asset_id', text('occurred_at DESC'), 'id'),
        {'schema': 'portfolio'}
    )

    id: Mapped[uuid.UUID] = mapped_column(Uuid, primary_key=True, server_default=text('uuidv7()'))
    asset_id: Mapped[uuid.UUID] = mapped_column(Uuid, nullable=False)
    direction: Mapped[str] = mapped_column(String(8), nullable=False)
    units: Mapped[decimal.Decimal] = mapped_column(Numeric(38, 18), nullable=False)
    occurred_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False)
    recorded_at: Mapped[datetime.datetime] = mapped_column(TIMESTAMP(True, 3), nullable=False, server_default=text('now()'))
    signed_units: Mapped[Optional[decimal.Decimal]] = mapped_column(Numeric(38, 18), Computed("\nCASE direction\n    WHEN 'ADD'::text THEN units\n    ELSE (- units)\nEND", persisted=True))

    asset: Mapped['Asset'] = relationship('Asset', back_populates='unit_transaction')
