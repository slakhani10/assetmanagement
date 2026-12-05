import pytest
from flask_migrate import upgrade

from assetmgmt import MIGRATIONS_DIR, create_app
from assetmgmt.storage import LocalDocumentStore


@pytest.fixture()
def app(tmp_path):
    app = create_app({
        "TESTING": True,
        "WTF_CSRF_ENABLED": False,
        "SQLALCHEMY_DATABASE_URI": f"sqlite:///{tmp_path / 'test.db'}",
        "UPLOAD_DIR": str(tmp_path / "uploads"),
    })
    app.extensions["document_store"] = LocalDocumentStore(tmp_path / "uploads")
    with app.app_context():
        upgrade(directory=MIGRATIONS_DIR)  # build the schema exactly as production does
    yield app


@pytest.fixture()
def client(app):
    return app.test_client()
