#!/usr/bin/env bash
# Deploys an application package built by scripts/build_package.sh to the private web app:
#   1. uploads it to the private Blob Storage container (named after its content hash)
#   2. points the web app at it (WEBSITE_RUN_FROM_PACKAGE), which restarts the app; on start-up the
#      app applies database migrations
#   3. waits until https://<app>/healthz reports the package's version
#
# Usage: scripts/deploy_app.sh <dist/app.zip> [resource-group]
#   The resource group defaults to $RESOURCE_GROUP. It may hold other resources (Terraform state, the
#   runners, other apps): the web app and storage account are found by the names Terraform gives them,
#   app-$PROJECT-$ENVIRONMENT_NAME-* and st$PROJECT$ENVIRONMENT_NAME* (defaults assetmgmt, prod).
#
# Needs: Azure CLI signed in (az login / azure/login), Storage Blob Data Contributor on the storage
# account, Contributor on the web app. Step 3 needs a network path to the app's private endpoint (the
# private runners, the jumpbox or a VPN); elsewhere set SKIP_HEALTH_CHECK=1.
set -euo pipefail

PACKAGE="${1:?usage: $0 <package.zip> [resource-group]}"
RESOURCE_GROUP="${2:-${RESOURCE_GROUP:?set RESOURCE_GROUP or pass the resource group as the second argument}}"
NAME="${PROJECT:-assetmgmt}-${ENVIRONMENT_NAME:-prod}"
COMPACT="${PROJECT:-assetmgmt}${ENVIRONMENT_NAME:-prod}"
CONTAINER="app-packages"
TIMEOUT_SECONDS="${HEALTH_TIMEOUT_SECONDS:-900}"

[ -f "$PACKAGE" ] || { echo "Package not found: $PACKAGE" >&2; exit 1; }
VERSION="$(unzip -p "$PACKAGE" assetmgmt/VERSION 2>/dev/null | tr -d '[:space:]')"
VERSION="${VERSION:-dev}"

APP="$(az webapp list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'app-$NAME-')].name | [0]" -o tsv)"
ACCOUNT="$(az storage account list -g "$RESOURCE_GROUP" --query "[?starts_with(name, 'st$COMPACT')].name | [0]" -o tsv)"
if [ -z "$APP" ] || [ -z "$ACCOUNT" ]; then
  echo "No web app or storage account found in $RESOURCE_GROUP" >&2
  exit 1
fi
HOST="$(az webapp show -g "$RESOURCE_GROUP" -n "$APP" --query defaultHostName -o tsv)"
BLOB_ENDPOINT="$(az storage account show -g "$RESOURCE_GROUP" -n "$ACCOUNT" --query primaryEndpoints.blob -o tsv)"

BLOB="app-$(md5sum "$PACKAGE" | cut -c1-32).zip"
URL="${BLOB_ENDPOINT}${CONTAINER}/${BLOB}"
echo "Deploying version $VERSION to $APP ($RESOURCE_GROUP) from $URL"

az storage blob upload --auth-mode login --only-show-errors \
  --account-name "$ACCOUNT" --container-name "$CONTAINER" --name "$BLOB" \
  --file "$PACKAGE" --content-type application/zip --overwrite >/dev/null

CURRENT="$(az webapp config appsettings list -g "$RESOURCE_GROUP" -n "$APP" \
  --query "[?name=='WEBSITE_RUN_FROM_PACKAGE'].value | [0]" -o tsv)"
if [ "$CURRENT" = "$URL" ]; then
  echo "This package is already deployed; restarting to be sure it is running."
  az webapp restart -g "$RESOURCE_GROUP" -n "$APP" --only-show-errors
else
  # Changing an app setting restarts the app with the new package.
  az webapp config appsettings set -g "$RESOURCE_GROUP" -n "$APP" --only-show-errors \
    --settings "WEBSITE_RUN_FROM_PACKAGE=$URL" >/dev/null
fi

if [ "${SKIP_HEALTH_CHECK:-0}" = "1" ]; then
  echo "Skipping health check. Previous package URL (to roll back): ${CURRENT:-none}"
  exit 0
fi

echo "Waiting for https://$HOST/healthz to report version $VERSION (up to ${TIMEOUT_SECONDS}s)..."
deadline=$((SECONDS + TIMEOUT_SECONDS))
while [ "$SECONDS" -lt "$deadline" ]; do
  body="$(curl -fsS --max-time 10 "https://$HOST/healthz" 2>/dev/null || true)"
  if [ -n "$body" ] && [ "$(jq -r '.version // empty' <<<"$body" 2>/dev/null)" = "$VERSION" ]; then
    echo "Deployed: $body"
    exit 0
  fi
  sleep 15
done

echo "The app did not report version $VERSION within ${TIMEOUT_SECONDS}s. Last response: ${body:-none}" >&2
echo "Check the app's logs (Log Analytics: AppServiceConsoleLogs) - a failed database migration stops start-up." >&2
echo "To roll back: az webapp config appsettings set -g $RESOURCE_GROUP -n $APP --settings WEBSITE_RUN_FROM_PACKAGE=${CURRENT:-<previous package URL>}" >&2
exit 1
