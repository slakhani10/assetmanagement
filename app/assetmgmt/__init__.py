"""Real estate asset management web application."""
from __future__ import annotations

import os
from decimal import Decimal
from pathlib import Path

from flask import Flask
from flask_migrate import Migrate
from flask_wtf.csrf import CSRFProtect

from .models import db
from .storage import build_store

csrf = CSRFProtect()
migrate = Migrate()
MIGRATIONS_DIR = str(Path(__file__).resolve().parent.parent / "migrations")


def _database_url() -> str:
    url = os.environ.get("DATABASE_URL")
    if not url:
        instance = Path(__file__).resolve().parent.parent / "instance"
        instance.mkdir(exist_ok=True)
        return f"sqlite:///{instance / 'assetmgmt.db'}"
    # SQLAlchemy needs the psycopg (v3) driver name.
    if url.startswith("postgres://"):
        url = "postgresql://" + url[len("postgres://"):]
    if url.startswith("postgresql://"):
        url = "postgresql+psycopg://" + url[len("postgresql://"):]
    return url


def create_app(test_config: dict | None = None) -> Flask:
    app = Flask(__name__)
    app.config.update(
        SECRET_KEY=os.environ.get("SECRET_KEY", "dev-only-change-me"),
        SQLALCHEMY_DATABASE_URI=_database_url(),
        SQLALCHEMY_ENGINE_OPTIONS={"pool_pre_ping": True, "pool_recycle": 1800},
        MAX_CONTENT_LENGTH=int(os.environ.get("MAX_UPLOAD_MB", "50")) * 1024 * 1024,
        AZURE_STORAGE_ACCOUNT_URL=os.environ.get("AZURE_STORAGE_ACCOUNT_URL"),
        AZURE_STORAGE_CONTAINER=os.environ.get("AZURE_STORAGE_CONTAINER", "lease-documents"),
        AZURE_CLIENT_ID=os.environ.get("AZURE_CLIENT_ID"),
        UPLOAD_DIR=os.environ.get("UPLOAD_DIR", str(Path(__file__).resolve().parent.parent / "uploads")),
        SESSION_COOKIE_SECURE=bool(os.environ.get("WEBSITE_SITE_NAME")),  # true when running in App Service
        SESSION_COOKIE_HTTPONLY=True,
        SESSION_COOKIE_SAMESITE="Lax",
    )
    if test_config:
        app.config.update(test_config)

    db.init_app(app)
    # render_as_batch lets the same migrations alter tables on SQLite (local dev) as well as PostgreSQL.
    migrate.init_app(app, db, directory=MIGRATIONS_DIR, render_as_batch=True, compare_type=True)
    csrf.init_app(app)
    app.extensions["document_store"] = build_store(app.config)

    from .routes import bp
    app.register_blueprint(bp)

    @app.template_filter("money")
    def money(value):
        if value is None:
            return "—"
        value = Decimal(value)
        sign = "-" if value < 0 else ""
        return f"{sign}${abs(value):,.2f}"

    @app.template_filter("pct")
    def pct(value, places=2):
        if value is None:
            return "—"
        return f"{Decimal(value) * 100:.{places}f}%"

    @app.template_filter("dt")
    def dt(value, fmt="%m/%d/%Y"):
        return value.strftime(fmt) if value else "—"

    # The schema is managed by Alembic migrations (see migrate.py), not created here.
    return app
