import io

from alembic.autogenerate import compare_metadata
from alembic.migration import MigrationContext
from sqlalchemy import create_engine, inspect

from assetmgmt.models import LeaseDocument, RentPayment, db


def test_migrations_match_models(app):
    """Fails if models.py changed without a matching migration."""
    with app.app_context():
        with db.engine.connect() as conn:
            ctx = MigrationContext.configure(conn, opts={"compare_type": True})
            diffs = compare_metadata(ctx, db.metadata)
    assert diffs == []


def test_migrate_adopts_database_created_without_migrations(tmp_path, monkeypatch):
    """A database built by the earlier create_all() version is stamped and upgraded, keeping its data."""
    import migrate
    from sqlalchemy import text

    url = f"sqlite:///{tmp_path / 'legacy.db'}"
    engine = create_engine(url)
    with engine.begin() as conn:  # the 0001 schema, as create_all() made it, with one row
        conn.execute(text("CREATE TABLE properties (id INTEGER PRIMARY KEY, name VARCHAR(200), address VARCHAR(400) NOT NULL,"
                          " annual_property_taxes NUMERIC(14,2) NOT NULL, cap_rate NUMERIC(6,4) NOT NULL,"
                          " expense_rate NUMERIC(6,4) NOT NULL, expense_basis VARCHAR(20) NOT NULL, notes TEXT,"
                          " created_at DATETIME)"))
        conn.execute(text("CREATE TABLE suites (id INTEGER PRIMARY KEY, property_id INTEGER NOT NULL REFERENCES properties(id),"
                          " suite_number VARCHAR(50) NOT NULL, square_feet INTEGER, status VARCHAR(20) NOT NULL,"
                          " tenant_name VARCHAR(200), lease_start DATE, lease_end DATE, monthly_rent NUMERIC(14,2) NOT NULL,"
                          " security_deposit NUMERIC(14,2), notes TEXT)"))
        conn.execute(text("CREATE TABLE lease_documents (id INTEGER PRIMARY KEY, suite_id INTEGER NOT NULL REFERENCES suites(id),"
                          " doc_type VARCHAR(50) NOT NULL, original_filename VARCHAR(255) NOT NULL, blob_name VARCHAR(500) NOT NULL UNIQUE,"
                          " content_type VARCHAR(150), size_bytes INTEGER, description VARCHAR(500), uploaded_at DATETIME)"))
        conn.execute(text("CREATE TABLE rent_payments (id INTEGER PRIMARY KEY, suite_id INTEGER NOT NULL REFERENCES suites(id),"
                          " period DATE NOT NULL, amount_due NUMERIC(14,2) NOT NULL, amount_paid NUMERIC(14,2) NOT NULL,"
                          " paid_on DATE, notes VARCHAR(500))"))
        conn.execute(text("INSERT INTO properties (address, annual_property_taxes, cap_rate, expense_rate, expense_basis)"
                          " VALUES ('1 Legacy Way', 0, 0.08, 0.01, 'gross_rent')"))
    monkeypatch.setenv("DATABASE_URL", url)
    migrate.run()
    migrate.run()  # idempotent

    insp = inspect(engine)
    assert "uploaded_by" in {c["name"] for c in insp.get_columns("lease_documents")}
    assert "updated_by" in {c["name"] for c in insp.get_columns("rent_payments")}
    with engine.connect() as conn:
        assert conn.execute(text("SELECT version_num FROM alembic_version")).scalar() == "0002"
        assert conn.execute(text("SELECT address FROM properties")).scalar() == "1 Legacy Way"


def test_signed_in_user_is_recorded(client, app):
    headers = {"X-MS-CLIENT-PRINCIPAL-NAME": "pat@contoso.com"}
    client.post("/properties/new", data={"address": "9 Elm St"}, headers=headers)
    client.post("/properties/1/suites/new", data={"suite_number": "1", "status": "leased", "tenant_name": "T",
                                                  "monthly_rent": "100"}, headers=headers)
    client.post("/suites/1/payments", data={"period": "2026-12", "amount_paid": "100"}, headers=headers)
    client.post("/suites/1/documents", data={"files": (io.BytesIO(b"x"), "l.pdf")},
                content_type="multipart/form-data", headers=headers)
    page = client.get("/suites/1", headers=headers)
    assert b"pat@contoso.com" in page.data and b"Sign out" in page.data
    with app.app_context():
        assert db.session.query(RentPayment).one().updated_by == "pat@contoso.com"
        assert db.session.query(LeaseDocument).one().uploaded_by == "pat@contoso.com"
    # no header (auth disabled / local dev): no user shown
    assert b"Sign out" not in client.get("/").data
