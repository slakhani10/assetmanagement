"""Bring the database schema up to date. Run before the web server starts.

* Serialises concurrent runs (several App Service instances starting together) with a
  PostgreSQL advisory lock.
* Adopts databases created before migrations existed (tables present, no alembic_version)
  by stamping them at the baseline revision, then upgrading.
"""
from __future__ import annotations

import logging
import sys

from flask_migrate import stamp, upgrade
from sqlalchemy import inspect, text

from assetmgmt import MIGRATIONS_DIR, create_app
from assetmgmt.models import db

BASELINE_REVISION = "0001"
ADVISORY_LOCK_KEY = 0x41535345544D  # arbitrary constant shared by every instance ("ASSETM")

log = logging.getLogger("migrate")
log.setLevel(logging.INFO)  # alembic.ini sets the root logger to WARN


def run() -> None:
    app = create_app()
    with app.app_context():
        engine = db.engine
        is_postgres = engine.dialect.name == "postgresql"
        with engine.connect() as lock_conn:
            if is_postgres:
                log.info("Waiting for migration lock")
                lock_conn.execute(text("SELECT pg_advisory_lock(:k)"), {"k": ADVISORY_LOCK_KEY})
                lock_conn.commit()
            try:
                tables = set(inspect(engine).get_table_names())
                if "properties" in tables and "alembic_version" not in tables:
                    log.info("Existing schema without migration history: stamping %s", BASELINE_REVISION)
                    stamp(directory=MIGRATIONS_DIR, revision=BASELINE_REVISION)
                upgrade(directory=MIGRATIONS_DIR)
                log.info("Database schema is up to date")
            finally:
                if is_postgres:
                    lock_conn.execute(text("SELECT pg_advisory_unlock(:k)"), {"k": ADVISORY_LOCK_KEY})
                    lock_conn.commit()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s", stream=sys.stdout)
    run()
