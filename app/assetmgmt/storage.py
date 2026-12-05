"""Lease document storage.

In Azure the documents live in a private Blob Storage container reached through a
private endpoint and authorised with the web app's managed identity (no keys or SAS).
Locally (no AZURE_STORAGE_ACCOUNT_URL set) files are written to a folder on disk.
"""
from __future__ import annotations

import os
from pathlib import Path
from typing import Protocol


class DocumentStore(Protocol):
    def save(self, name: str, data: bytes, content_type: str | None) -> None: ...
    def read(self, name: str) -> bytes: ...
    def delete(self, name: str) -> None: ...


class LocalDocumentStore:
    def __init__(self, root: str | os.PathLike):
        self.root = Path(root).resolve()
        self.root.mkdir(parents=True, exist_ok=True)

    def _path(self, name: str) -> Path:
        path = (self.root / name).resolve()
        if self.root not in path.parents:
            raise ValueError("Invalid document path")
        return path

    def save(self, name, data, content_type):
        path = self._path(name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def read(self, name):
        return self._path(name).read_bytes()

    def delete(self, name):
        self._path(name).unlink(missing_ok=True)


class BlobDocumentStore:
    def __init__(self, account_url: str, container: str, client_id: str | None = None):
        from azure.identity import DefaultAzureCredential
        from azure.storage.blob import BlobServiceClient

        credential = DefaultAzureCredential(managed_identity_client_id=client_id)
        self.container = BlobServiceClient(account_url, credential=credential).get_container_client(container)

    def save(self, name, data, content_type):
        from azure.storage.blob import ContentSettings

        self.container.upload_blob(
            name, data, overwrite=False, content_settings=ContentSettings(content_type=content_type)
        )

    def read(self, name):
        return self.container.download_blob(name).readall()

    def delete(self, name):
        self.container.delete_blob(name, delete_snapshots="include")


def build_store(config) -> DocumentStore:
    if config.get("AZURE_STORAGE_ACCOUNT_URL"):
        return BlobDocumentStore(
            config["AZURE_STORAGE_ACCOUNT_URL"],
            config["AZURE_STORAGE_CONTAINER"],
            config.get("AZURE_CLIENT_ID"),
        )
    return LocalDocumentStore(config["UPLOAD_DIR"])
