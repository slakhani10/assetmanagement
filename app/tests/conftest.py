import pytest

from assetmgmt import create_app
from assetmgmt.models import db


@pytest.fixture()
def app(tmp_path):
    app = create_app({
        "TESTING": True,
        "WTF_CSRF_ENABLED": False,
        "SQLALCHEMY_DATABASE_URI": f"sqlite:///{tmp_path / 'test.db'}",
        "UPLOAD_DIR": str(tmp_path / "uploads"),
    })
    # create_app built the store from the default dir; point it at the temp dir.
    from assetmgmt.storage import LocalDocumentStore
    app.extensions["document_store"] = LocalDocumentStore(tmp_path / "uploads")
    with app.app_context():
        db.create_all()
    yield app


@pytest.fixture()
def client(app):
    return app.test_client()
