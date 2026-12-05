import io
from decimal import Decimal

from assetmgmt.models import LeaseDocument, Property, RentPayment, Suite, db


def _make_property(client, **overrides):
    data = {"address": "100 Main St, Springfield, IL 62701", "name": "Main Plaza",
            "annual_property_taxes": "30,000", "cap_rate": "8", "expense_rate": "1", "expense_basis": "gross_rent"}
    data.update(overrides)
    resp = client.post("/properties/new", data=data)
    assert resp.status_code == 302
    return int(resp.headers["Location"].rstrip("/").split("/")[-1])


def _make_suite(client, pid, number, rent, sf=1000, status="leased", tenant="Acme"):
    resp = client.post(f"/properties/{pid}/suites/new", data={
        "suite_number": number, "status": status, "square_feet": str(sf), "tenant_name": tenant,
        "lease_start": "2025-01-01", "lease_end": "2030-12-31", "monthly_rent": rent,
    })
    assert resp.status_code == 302, resp.data
    return int(resp.headers["Location"].rstrip("/").split("/")[-1])


def test_full_flow(client, app):
    pid = _make_property(client)
    _make_suite(client, pid, "101", "10000")
    sid = _make_suite(client, pid, "102", "10000")
    _make_suite(client, pid, "103", "5000", status="vacant", tenant="")

    with app.app_context():
        prop = db.session.get(Property, pid)
        assert prop.gross_annual_rent == Decimal("240000")
        assert prop.cap_rate == Decimal("0.08")

    page = client.get(f"/properties/{pid}")
    assert b"$2,595,000.00" in page.data

    roll = client.get(f"/properties/{pid}/rent-roll")
    assert roll.status_code == 200 and b"VACANT" in roll.data and b"$240,000.00" in roll.data

    csv = client.get(f"/properties/{pid}/rent-roll.csv")
    assert csv.mimetype == "text/csv" and b"2595000.00" in csv.data

    # rent tracking
    client.post(f"/properties/{pid}/post-charges", data={"period": "2026-11"})
    client.post(f"/suites/{sid}/payments", data={"period": "2026-11", "amount_due": "10000", "amount_paid": "4000"})
    with app.app_context():
        assert db.session.query(RentPayment).count() == 2
        assert db.session.get(Suite, sid).balance_due == Decimal("6000")

    # documents
    resp = client.post(f"/suites/{sid}/documents", data={
        "doc_type": "Lease", "files": (io.BytesIO(b"%PDF-1.4 test"), "lease.pdf"),
    }, content_type="multipart/form-data")
    assert resp.status_code == 302
    with app.app_context():
        doc = db.session.query(LeaseDocument).one()
        doc_id = doc.id
    dl = client.get(f"/documents/{doc_id}")
    assert dl.data == b"%PDF-1.4 test"

    bad = client.post(f"/suites/{sid}/documents", data={"files": (io.BytesIO(b"x"), "evil.exe")},
                      content_type="multipart/form-data", follow_redirects=True)
    assert b"not allowed" in bad.data

    assert client.get("/").status_code == 200
    assert client.get("/reports/portfolio-rent-roll").status_code == 200
    assert client.get("/healthz").json == {"status": "ok", "version": "dev"}

    client.post(f"/properties/{pid}/delete")
    with app.app_context():
        assert db.session.query(LeaseDocument).count() == 0


def test_validation(client):
    resp = client.post("/properties/new", data={"address": ""}, follow_redirects=True)
    assert b"address is required" in resp.data
    pid = _make_property(client)
    _make_suite(client, pid, "101", "1000")
    dup = client.post(f"/properties/{pid}/suites/new", data={"suite_number": "101", "status": "vacant"},
                      follow_redirects=True)
    assert b"already exists" in dup.data


def test_database_url_normalisation(monkeypatch):
    from assetmgmt import _database_url
    monkeypatch.setenv("DATABASE_URL", "postgresql://u:p@h:5432/db?sslmode=require")
    assert _database_url() == "postgresql+psycopg://u:p@h:5432/db?sslmode=require"
    monkeypatch.setenv("DATABASE_URL", "postgres://u:p@h/db")
    assert _database_url().startswith("postgresql+psycopg://")
