"""Database models for the asset management platform."""
from __future__ import annotations

from datetime import date, datetime, timezone
from decimal import Decimal

from flask_sqlalchemy import SQLAlchemy
from sqlalchemy import MetaData

# Deterministic constraint names so Alembic migrations can alter/drop them on any database.
NAMING_CONVENTION = {
    "ix": "ix_%(column_0_label)s",
    "uq": "uq_%(table_name)s_%(column_0_name)s",
    "ck": "ck_%(table_name)s_%(constraint_name)s",
    "fk": "fk_%(table_name)s_%(column_0_name)s_%(referred_table_name)s",
    "pk": "pk_%(table_name)s",
}

db = SQLAlchemy(metadata=MetaData(naming_convention=NAMING_CONVENTION))

ZERO = Decimal("0.00")

EXPENSE_BASIS_CHOICES = {
    "gross_rent": "% of gross annual rent",
    "asset_value": "% of asset value",
}

DOC_TYPES = ["Lease", "Amendment", "Renewal", "Estoppel", "SNDA", "Guaranty", "Insurance Certificate", "Other"]


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class Property(db.Model):
    __tablename__ = "properties"

    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(200))
    address = db.Column(db.String(400), nullable=False)
    annual_property_taxes = db.Column(db.Numeric(14, 2), nullable=False, default=ZERO)
    cap_rate = db.Column(db.Numeric(6, 4), nullable=False, default=Decimal("0.08"))
    expense_rate = db.Column(db.Numeric(6, 4), nullable=False, default=Decimal("0.01"))
    expense_basis = db.Column(db.String(20), nullable=False, default="gross_rent")
    notes = db.Column(db.Text)
    created_at = db.Column(db.DateTime(timezone=True), default=utcnow)

    suites = db.relationship(
        "Suite", back_populates="prop", cascade="all, delete-orphan", order_by="Suite.suite_number"
    )

    @property
    def display_name(self) -> str:
        return self.name or self.address

    @property
    def total_square_feet(self) -> int:
        return sum(s.square_feet or 0 for s in self.suites)

    @property
    def leased_square_feet(self) -> int:
        return sum(s.square_feet or 0 for s in self.suites if s.is_leased)

    @property
    def occupancy(self) -> Decimal | None:
        """Physical occupancy by square feet, or by suite count when no SF is recorded."""
        total_sf = self.total_square_feet
        if total_sf:
            return Decimal(self.leased_square_feet) / Decimal(total_sf)
        if self.suites:
            return Decimal(sum(1 for s in self.suites if s.is_leased)) / Decimal(len(self.suites))
        return None

    @property
    def gross_monthly_rent(self) -> Decimal:
        return sum((s.current_monthly_rent for s in self.suites), ZERO)

    @property
    def gross_annual_rent(self) -> Decimal:
        return self.gross_monthly_rent * 12


class Suite(db.Model):
    __tablename__ = "suites"

    id = db.Column(db.Integer, primary_key=True)
    property_id = db.Column(db.Integer, db.ForeignKey("properties.id", ondelete="CASCADE"), nullable=False, index=True)
    suite_number = db.Column(db.String(50), nullable=False)
    square_feet = db.Column(db.Integer)
    status = db.Column(db.String(20), nullable=False, default="vacant")  # leased | vacant
    tenant_name = db.Column(db.String(200))
    lease_start = db.Column(db.Date)
    lease_end = db.Column(db.Date)
    monthly_rent = db.Column(db.Numeric(14, 2), nullable=False, default=ZERO)
    security_deposit = db.Column(db.Numeric(14, 2))
    notes = db.Column(db.Text)

    prop = db.relationship("Property", back_populates="suites")
    payments = db.relationship(
        "RentPayment", back_populates="suite", cascade="all, delete-orphan", order_by="RentPayment.period.desc()"
    )
    documents = db.relationship(
        "LeaseDocument", back_populates="suite", cascade="all, delete-orphan", order_by="LeaseDocument.uploaded_at.desc()"
    )

    __table_args__ = (db.UniqueConstraint("property_id", "suite_number", name="uq_suite_per_property"),)

    @property
    def is_leased(self) -> bool:
        return self.status == "leased"

    @property
    def current_monthly_rent(self) -> Decimal:
        """Contract rent counted toward the rent roll (vacant suites contribute zero)."""
        return Decimal(self.monthly_rent or 0) if self.is_leased else ZERO

    @property
    def annual_rent(self) -> Decimal:
        return self.current_monthly_rent * 12

    @property
    def rent_per_sf(self) -> Decimal | None:
        if self.is_leased and self.square_feet:
            return (self.annual_rent / Decimal(self.square_feet)).quantize(Decimal("0.01"))
        return None

    def months_remaining(self, as_of: date | None = None) -> int | None:
        if not (self.is_leased and self.lease_end):
            return None
        as_of = as_of or date.today()
        months = (self.lease_end.year - as_of.year) * 12 + (self.lease_end.month - as_of.month)
        return max(months, 0)

    @property
    def balance_due(self) -> Decimal:
        return sum((p.balance for p in self.payments), ZERO)


class RentPayment(db.Model):
    """One rent period (month) for a suite: what was billed and what was collected."""

    __tablename__ = "rent_payments"

    id = db.Column(db.Integer, primary_key=True)
    suite_id = db.Column(db.Integer, db.ForeignKey("suites.id", ondelete="CASCADE"), nullable=False, index=True)
    period = db.Column(db.Date, nullable=False)  # first day of the month
    amount_due = db.Column(db.Numeric(14, 2), nullable=False, default=ZERO)
    amount_paid = db.Column(db.Numeric(14, 2), nullable=False, default=ZERO)
    paid_on = db.Column(db.Date)
    notes = db.Column(db.String(500))
    updated_by = db.Column(db.String(255))  # signed-in user (Entra ID) who last saved this record

    suite = db.relationship("Suite", back_populates="payments")

    __table_args__ = (db.UniqueConstraint("suite_id", "period", name="uq_payment_period"),)

    @property
    def balance(self) -> Decimal:
        return Decimal(self.amount_due or 0) - Decimal(self.amount_paid or 0)

    @property
    def status(self) -> str:
        if self.balance <= 0:
            return "Paid"
        if self.amount_paid and self.amount_paid > 0:
            return "Partial"
        return "Unpaid"


class LeaseDocument(db.Model):
    __tablename__ = "lease_documents"

    id = db.Column(db.Integer, primary_key=True)
    suite_id = db.Column(db.Integer, db.ForeignKey("suites.id", ondelete="CASCADE"), nullable=False, index=True)
    doc_type = db.Column(db.String(50), nullable=False, default="Lease")
    original_filename = db.Column(db.String(255), nullable=False)
    blob_name = db.Column(db.String(500), nullable=False, unique=True)
    content_type = db.Column(db.String(150))
    size_bytes = db.Column(db.Integer)
    description = db.Column(db.String(500))
    uploaded_at = db.Column(db.DateTime(timezone=True), default=utcnow)
    uploaded_by = db.Column(db.String(255))  # signed-in user (Entra ID) who uploaded the file

    suite = db.relationship("Suite", back_populates="documents")
