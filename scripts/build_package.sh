#!/usr/bin/env bash
# Builds dist/app.zip: the application code plus its dependencies (Linux x86_64 wheels for the
# App Service Python runtime) in ./packages. App Service runs it directly (WEBSITE_RUN_FROM_PACKAGE),
# so no build happens in Azure and the app needs no access to PyPI at runtime.
set -euo pipefail

PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
# Reported by /healthz so a deployment can confirm the new code is live (CI passes the commit SHA).
BUILD_VERSION="${BUILD_VERSION:-dev}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build/package"
DIST="$ROOT/dist"

rm -rf "$BUILD"
mkdir -p "$BUILD/packages" "$DIST"

python3 -m pip install \
  --quiet \
  --disable-pip-version-check \
  --requirement "$ROOT/app/requirements.txt" \
  --target "$BUILD/packages" \
  --platform manylinux_2_28_x86_64 \
  --platform manylinux2014_x86_64 \
  --implementation cp \
  --python-version "$PYTHON_VERSION" \
  --only-binary=:all: \
  --upgrade

cp "$ROOT/app/wsgi.py" "$ROOT/app/migrate.py" "$BUILD/"
cp -r "$ROOT/app/assetmgmt" "$ROOT/app/migrations" "$BUILD/"
find "$BUILD" -name '__pycache__' -type d -prune -exec rm -rf {} +
printf '%s\n' "$BUILD_VERSION" > "$BUILD/assetmgmt/VERSION"

rm -f "$DIST/app.zip"
# Fixed timestamps keep the zip byte-identical between builds of the same code, so Terraform only
# redeploys when something actually changed.
find "$BUILD" -exec touch -h -d '2020-01-01T00:00:00Z' {} +
(cd "$BUILD" && find . -type f | LC_ALL=C sort | zip -q -X -D "$DIST/app.zip" -@)

echo "Built $DIST/app.zip ($(du -h "$DIST/app.zip" | cut -f1)) for Python $PYTHON_VERSION, version $BUILD_VERSION"
