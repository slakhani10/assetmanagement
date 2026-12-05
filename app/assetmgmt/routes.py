"""HTTP routes: properties, suites, rent tracking, lease documents and reports."""
from __future__ import annotations

import csv
import io
import mimetypes
import uuid
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from pathlib import Path

from flask import (
    Blueprint, Response, abort, current_app, flash, redirect, render_template, request, url_for,
)
from sqlalchemy import select
from werkzeug.utils import secure_filename

from .models import (
    DOC_TYPES, EXPENSE_BASIS_CHOICES, LeaseDocument, Property, RentPayment, Suite, db,
)
from .valuation import value_property

bp = Blueprint("main", __name__)

ALLOWED_EXTENSIONS = {"pdf", "doc", "docx", "xls", "xlsx", "csv", "txt", "png", "jpg", "jpeg", "tif", "tiff", "msg", "eml"}


class FormError(ValueError):
    pass


# --------------------------------------------------------------------------- helpers

def _store():
    return current_app.extensions["document_store"]


def current_user() -> str | None:
    """Signed-in user's name from App Service Authentication (Easy Auth).

    App Service sets this header itself after Microsoft Entra ID sign-in and strips any copy
    sent by the client, so it can be trusted when authentication is enabled on the site.
    """
    return request.headers.get("X-MS-CLIENT-PRINCIPAL-NAME") or None


@bp.app_context_processor
def inject_user():
    return {"current_user": current_user()}


def _decimal(field: str, label: str, *, required=False, default=None, minimum=Decimal("0")) -> Decimal | None:
    raw = (request.form.get(field) or "").replace(",", "").replace("$", "").strip()
    if not raw:
        if required:
            raise FormError(f"{label} is required.")
        return default
    try:
        value = Decimal(raw)
    except InvalidOperation:
        raise FormError(f"{label} must be a number.")
    if minimum is not None and value < minimum:
        raise FormError(f"{label} cannot be negative.")
    return value


def _percent(field: str, label: str, default: Decimal) -> Decimal:
    """Read a percentage typed as e.g. '8' or '8%' and return a fraction (0.08)."""
    raw = (request.form.get(field) or "").replace("%", "").strip()
    if not raw:
        return default
    try:
        value = Decimal(raw) / 100
    except InvalidOperation:
        raise FormError(f"{label} must be a number.")
    if value < 0 or value >= 1:
        raise FormError(f"{label} must be between 0 and 100.")
    return value


def _int(field: str, label: str) -> int | None:
    raw = (request.form.get(field) or "").replace(",", "").strip()
    if not raw:
        return None
    try:
        value = int(raw)
    except ValueError:
        raise FormError(f"{label} must be a whole number.")
    if value < 0:
        raise FormError(f"{label} cannot be negative.")
    return value


def _date(field: str, label: str) -> date | None:
    raw = (request.form.get(field) or "").strip()
    if not raw:
        return None
    try:
        return date.fromisoformat(raw)
    except ValueError:
        raise FormError(f"{label} must be a valid date.")


def _month(raw: str | None, label="Month") -> date:
    try:
        return datetime.strptime((raw or "").strip(), "%Y-%m").date().replace(day=1)
    except ValueError:
        raise FormError(f"{label} must be in YYYY-MM format.")


def _as_of() -> date:
    raw = request.args.get("as_of")
    try:
        return date.fromisoformat(raw) if raw else date.today()
    except ValueError:
        return date.today()


# --------------------------------------------------------------------------- dashboard

def _app_version() -> str:
    """Build version stamped into the package by scripts/build_package.sh ("dev" when run from source)."""
    try:
        return (Path(__file__).with_name("VERSION")).read_text().strip() or "dev"
    except OSError:
        return "dev"


APP_VERSION = _app_version()


@bp.get("/healthz")
def healthz():
    db.session.execute(select(1))
    return {"status": "ok", "version": APP_VERSION}


@bp.get("/")
def dashboard():
    properties = db.session.scalars(select(Property).order_by(Property.name, Property.address)).all()
    rows = [(p, value_property(p)) for p in properties]
    totals = {
        "suites": sum(len(p.suites) for p in properties),
        "annual_rent": sum((v.gross_annual_rent for _, v in rows), Decimal(0)),
        "noi": sum((v.net_operating_income for _, v in rows), Decimal(0)),
        "value": sum((v.asset_value for _, v in rows), Decimal(0)),
    }
    return render_template("dashboard.html", rows=rows, totals=totals)


# --------------------------------------------------------------------------- properties

def _apply_property_form(prop: Property) -> None:
    address = (request.form.get("address") or "").strip()
    if not address:
        raise FormError("Property address is required.")
    basis = request.form.get("expense_basis", "gross_rent")
    if basis not in EXPENSE_BASIS_CHOICES:
        raise FormError("Choose a valid maintenance & insurance basis.")
    prop.address = address
    prop.name = (request.form.get("name") or "").strip() or None
    prop.annual_property_taxes = _decimal("annual_property_taxes", "Annual property taxes", default=Decimal(0))
    prop.cap_rate = _percent("cap_rate", "Cap rate", Decimal("0.08"))
    if prop.cap_rate <= 0:
        raise FormError("Cap rate must be greater than zero.")
    prop.expense_rate = _percent("expense_rate", "Maintenance & insurance rate", Decimal("0.01"))
    prop.expense_basis = basis
    prop.notes = (request.form.get("notes") or "").strip() or None


@bp.route("/properties/new", methods=["GET", "POST"])
def property_new():
    prop = Property(cap_rate=Decimal("0.08"), expense_rate=Decimal("0.01"), expense_basis="gross_rent",
                    annual_property_taxes=Decimal(0))
    if request.method == "POST":
        try:
            _apply_property_form(prop)
        except FormError as exc:
            flash(str(exc), "error")
        else:
            db.session.add(prop)
            db.session.commit()
            flash("Property added. Now add its suites.", "success")
            return redirect(url_for("main.property_detail", property_id=prop.id))
    return render_template("property_form.html", prop=prop, basis_choices=EXPENSE_BASIS_CHOICES)


@bp.route("/properties/<int:property_id>/edit", methods=["GET", "POST"])
def property_edit(property_id):
    prop = db.get_or_404(Property, property_id)
    if request.method == "POST":
        try:
            _apply_property_form(prop)
        except FormError as exc:
            db.session.rollback()
            flash(str(exc), "error")
        else:
            db.session.commit()
            flash("Property updated.", "success")
            return redirect(url_for("main.property_detail", property_id=prop.id))
    return render_template("property_form.html", prop=prop, basis_choices=EXPENSE_BASIS_CHOICES)


@bp.post("/properties/<int:property_id>/delete")
def property_delete(property_id):
    prop = db.get_or_404(Property, property_id)
    blob_names = [d.blob_name for s in prop.suites for d in s.documents]
    db.session.delete(prop)
    db.session.commit()
    for name in blob_names:
        _safe_delete_blob(name)
    flash("Property deleted.", "success")
    return redirect(url_for("main.dashboard"))


@bp.get("/properties/<int:property_id>")
def property_detail(property_id):
    prop = db.get_or_404(Property, property_id)
    return render_template(
        "property_detail.html", prop=prop, val=value_property(prop),
        today=date.today(), this_month=date.today().strftime("%Y-%m"),
    )


@bp.post("/properties/<int:property_id>/post-charges")
def post_monthly_charges(property_id):
    """Create the month's rent charge for every leased suite that doesn't have one yet."""
    prop = db.get_or_404(Property, property_id)
    try:
        period = _month(request.form.get("period"))
    except FormError as exc:
        flash(str(exc), "error")
        return redirect(url_for("main.property_detail", property_id=prop.id))
    created = 0
    for suite in prop.suites:
        if not suite.is_leased or not suite.monthly_rent:
            continue
        if any(p.period == period for p in suite.payments):
            continue
        db.session.add(RentPayment(suite=suite, period=period, amount_due=suite.monthly_rent, amount_paid=Decimal(0)))
        created += 1
    db.session.commit()
    flash(f"Posted {created} rent charge(s) for {period:%B %Y}.", "success")
    return redirect(url_for("main.property_detail", property_id=prop.id))


# --------------------------------------------------------------------------- suites

def _apply_suite_form(suite: Suite) -> None:
    number = (request.form.get("suite_number") or "").strip()
    if not number:
        raise FormError("Suite number is required.")
    status = request.form.get("status", "vacant")
    if status not in ("leased", "vacant"):
        raise FormError("Invalid status.")
    suite.suite_number = number
    suite.status = status
    suite.square_feet = _int("square_feet", "Square feet")
    suite.tenant_name = (request.form.get("tenant_name") or "").strip() or None
    suite.lease_start = _date("lease_start", "Lease start")
    suite.lease_end = _date("lease_end", "Lease end")
    suite.monthly_rent = _decimal("monthly_rent", "Monthly rent", default=Decimal(0))
    suite.security_deposit = _decimal("security_deposit", "Security deposit")
    suite.notes = (request.form.get("notes") or "").strip() or None
    if suite.lease_start and suite.lease_end and suite.lease_end < suite.lease_start:
        raise FormError("Lease end must be after lease start.")
    if status == "leased" and not suite.tenant_name:
        raise FormError("A leased suite needs a tenant name.")
    duplicate = db.session.scalar(
        select(Suite).where(Suite.property_id == suite.property_id, Suite.suite_number == number, Suite.id != suite.id)
    ) if suite.property_id else None
    if duplicate:
        raise FormError(f"Suite {number} already exists on this property.")


@bp.route("/properties/<int:property_id>/suites/new", methods=["GET", "POST"])
def suite_new(property_id):
    prop = db.get_or_404(Property, property_id)
    suite = Suite(property_id=prop.id, status="leased", monthly_rent=Decimal(0))
    if request.method == "POST":
        try:
            with db.session.no_autoflush:
                _apply_suite_form(suite)
        except FormError as exc:
            flash(str(exc), "error")
        else:
            db.session.add(suite)
            db.session.commit()
            flash(f"Suite {suite.suite_number} added.", "success")
            return redirect(url_for("main.suite_detail", suite_id=suite.id))
    return render_template("suite_form.html", prop=prop, suite=suite)


@bp.route("/suites/<int:suite_id>/edit", methods=["GET", "POST"])
def suite_edit(suite_id):
    suite = db.get_or_404(Suite, suite_id)
    if request.method == "POST":
        try:
            with db.session.no_autoflush:
                _apply_suite_form(suite)
        except FormError as exc:
            db.session.rollback()
            flash(str(exc), "error")
        else:
            db.session.commit()
            flash("Suite updated.", "success")
            return redirect(url_for("main.suite_detail", suite_id=suite.id))
    return render_template("suite_form.html", prop=suite.prop, suite=suite)


@bp.post("/suites/<int:suite_id>/delete")
def suite_delete(suite_id):
    suite = db.get_or_404(Suite, suite_id)
    property_id = suite.property_id
    blob_names = [d.blob_name for d in suite.documents]
    db.session.delete(suite)
    db.session.commit()
    for name in blob_names:
        _safe_delete_blob(name)
    flash("Suite deleted.", "success")
    return redirect(url_for("main.property_detail", property_id=property_id))


@bp.get("/suites/<int:suite_id>")
def suite_detail(suite_id):
    suite = db.get_or_404(Suite, suite_id)
    return render_template(
        "suite_detail.html", suite=suite, prop=suite.prop, doc_types=DOC_TYPES,
        this_month=date.today().strftime("%Y-%m"), today=date.today(),
    )


# --------------------------------------------------------------------------- rent tracking

@bp.post("/suites/<int:suite_id>/payments")
def payment_save(suite_id):
    """Create or update the rent record for a month."""
    suite = db.get_or_404(Suite, suite_id)
    try:
        period = _month(request.form.get("period"))
        due = _decimal("amount_due", "Amount due", default=suite.monthly_rent or Decimal(0))
        paid = _decimal("amount_paid", "Amount paid", default=Decimal(0))
        paid_on = _date("paid_on", "Paid on")
    except FormError as exc:
        flash(str(exc), "error")
        return redirect(url_for("main.suite_detail", suite_id=suite.id))
    record = next((p for p in suite.payments if p.period == period), None)
    if record is None:
        record = RentPayment(suite=suite, period=period)
        db.session.add(record)
    record.amount_due = due
    record.amount_paid = paid
    record.paid_on = paid_on or (date.today() if paid else None)
    record.notes = (request.form.get("notes") or "").strip() or None
    record.updated_by = current_user()
    db.session.commit()
    flash(f"Rent for {period:%B %Y} saved.", "success")
    return redirect(url_for("main.suite_detail", suite_id=suite.id))


@bp.post("/payments/<int:payment_id>/delete")
def payment_delete(payment_id):
    payment = db.get_or_404(RentPayment, payment_id)
    suite_id = payment.suite_id
    db.session.delete(payment)
    db.session.commit()
    flash("Rent record removed.", "success")
    return redirect(url_for("main.suite_detail", suite_id=suite_id))


# --------------------------------------------------------------------------- lease documents

def _safe_delete_blob(name: str) -> None:
    try:
        _store().delete(name)
    except Exception:  # noqa: BLE001 - a missing blob must not block deleting the record
        current_app.logger.exception("Could not delete document %s", name)


@bp.post("/suites/<int:suite_id>/documents")
def document_upload(suite_id):
    suite = db.get_or_404(Suite, suite_id)
    files = [f for f in request.files.getlist("files") if f and f.filename]
    if not files:
        flash("Choose at least one file to upload.", "error")
        return redirect(url_for("main.suite_detail", suite_id=suite.id))
    doc_type = request.form.get("doc_type") if request.form.get("doc_type") in DOC_TYPES else "Other"
    description = (request.form.get("description") or "").strip() or None

    uploaded = 0
    for f in files:
        filename = secure_filename(f.filename) or "document"
        ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
        if ext not in ALLOWED_EXTENSIONS:
            flash(f"{f.filename}: file type .{ext or '?'} is not allowed.", "error")
            continue
        data = f.read()
        content_type = f.mimetype or mimetypes.guess_type(filename)[0] or "application/octet-stream"
        blob_name = f"properties/{suite.property_id}/suites/{suite.id}/{uuid.uuid4().hex}-{filename}"
        _store().save(blob_name, data, content_type)
        db.session.add(LeaseDocument(
            suite=suite, doc_type=doc_type, original_filename=f.filename[:255], blob_name=blob_name,
            content_type=content_type, size_bytes=len(data), description=description,
            uploaded_by=current_user(),
        ))
        uploaded += 1
    db.session.commit()
    if uploaded:
        flash(f"Uploaded {uploaded} document(s).", "success")
    return redirect(url_for("main.suite_detail", suite_id=suite.id))


@bp.get("/documents/<int:document_id>")
def document_download(document_id):
    doc = db.get_or_404(LeaseDocument, document_id)
    try:
        data = _store().read(doc.blob_name)
    except Exception:  # noqa: BLE001
        current_app.logger.exception("Could not read document %s", doc.blob_name)
        abort(404)
    disposition = "inline" if request.args.get("inline") else "attachment"
    safe_name = secure_filename(doc.original_filename) or "document"
    return Response(
        data,
        mimetype=doc.content_type or "application/octet-stream",
        headers={"Content-Disposition": f'{disposition}; filename="{safe_name}"',
                 "X-Content-Type-Options": "nosniff"},
    )


@bp.post("/documents/<int:document_id>/delete")
def document_delete(document_id):
    doc = db.get_or_404(LeaseDocument, document_id)
    suite_id = doc.suite_id
    blob = doc.blob_name
    db.session.delete(doc)
    db.session.commit()
    _safe_delete_blob(blob)
    flash("Document deleted.", "success")
    return redirect(url_for("main.suite_detail", suite_id=suite_id))


# --------------------------------------------------------------------------- reports

@bp.get("/properties/<int:property_id>/rent-roll")
def rent_roll(property_id):
    prop = db.get_or_404(Property, property_id)
    return render_template("rent_roll.html", prop=prop, val=value_property(prop), as_of=_as_of())


@bp.get("/properties/<int:property_id>/rent-roll.csv")
def rent_roll_csv(property_id):
    prop = db.get_or_404(Property, property_id)
    as_of = _as_of()
    val = value_property(prop)
    out = io.StringIO()
    w = csv.writer(out)
    w.writerow(["Rent Roll", prop.display_name])
    w.writerow(["Address", prop.address])
    w.writerow(["As of", as_of.isoformat()])
    w.writerow([])
    w.writerow(["Suite", "Tenant", "Status", "Square Feet", "Lease Start", "Lease End", "Months Remaining",
                "Monthly Rent", "Annual Rent", "Annual Rent / SF", "Security Deposit"])
    for s in prop.suites:
        w.writerow([
            s.suite_number, s.tenant_name or "VACANT", s.status.title(), s.square_feet or "",
            s.lease_start.isoformat() if s.lease_start else "", s.lease_end.isoformat() if s.lease_end else "",
            s.months_remaining(as_of) if s.months_remaining(as_of) is not None else "",
            f"{s.current_monthly_rent:.2f}", f"{s.annual_rent:.2f}",
            f"{s.rent_per_sf:.2f}" if s.rent_per_sf is not None else "",
            f"{s.security_deposit:.2f}" if s.security_deposit is not None else "",
        ])
    w.writerow(["TOTAL", "", "", prop.total_square_feet or "", "", "", "",
                f"{prop.gross_monthly_rent:.2f}", f"{prop.gross_annual_rent:.2f}", "", ""])
    w.writerow([])
    w.writerow(["Valuation"])
    w.writerow(["Gross annual rent", f"{val.gross_annual_rent:.2f}"])
    w.writerow(["Less: property taxes", f"{val.property_taxes:.2f}"])
    w.writerow([f"Less: maintenance & insurance ({val.expense_rate * 100:.2f}% of "
                f"{'gross rent' if val.expense_basis == 'gross_rent' else 'asset value'})",
                f"{val.maintenance_insurance:.2f}"])
    w.writerow(["Net operating income", f"{val.net_operating_income:.2f}"])
    w.writerow(["Cap rate", f"{val.cap_rate * 100:.2f}%"])
    w.writerow(["Asset value", f"{val.asset_value:.2f}"])
    slug = secure_filename(prop.display_name)[:60] or f"property-{prop.id}"
    return Response(out.getvalue(), mimetype="text/csv",
                    headers={"Content-Disposition": f'attachment; filename="rent-roll-{slug}-{as_of}.csv"'})


@bp.get("/reports/portfolio-rent-roll")
def portfolio_rent_roll():
    properties = db.session.scalars(select(Property).order_by(Property.name, Property.address)).all()
    rows = [(p, value_property(p)) for p in properties]
    return render_template("portfolio_rent_roll.html", rows=rows, as_of=_as_of())


@bp.app_errorhandler(413)
def too_large(_):
    flash(f"File is too large (limit {current_app.config['MAX_CONTENT_LENGTH'] // (1024 * 1024)} MB).", "error")
    return redirect(request.referrer or url_for("main.dashboard"))
