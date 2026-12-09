#!/bin/bash
# Registers this VM as a GitHub Actions runner and starts it as a service. Run on the VM by the
# "Deploy private GitHub runner" workflow through `az vm run-command invoke`:
#   register-runner.sh <repository URL> <registration token> <runner name> <labels>
# Prints RUNNER_READY on success; the workflow checks for it.
set -euo pipefail

REPO_URL="${1:?repository URL}"
TOKEN="${2:?registration token}"
NAME="${3:?runner name}"
LABELS="${4:?labels}"
DIR=/home/github-runner/actions-runner

# cloud-init installs the tools and stages the runner on first boot; wait for it.
cloud-init status --wait >/dev/null || true
if [ ! -f /opt/github-runner/staged ]; then
  echo "Runner software is not staged; see /var/log/cloud-init-output.log" >&2
  tail -n 40 /var/log/cloud-init-output.log >&2 || true
  exit 1
fi
cd "$DIR"

# Already registered and running: nothing to do (re-runs of the workflow are safe).
if [ -f .runner ] && systemctl is-active --quiet "actions.runner.*"; then
  echo "Runner $NAME is already registered and running"
  echo RUNNER_READY
  exit 0
fi

sudo -u github-runner ./config.sh --unattended --replace \
  --url "$REPO_URL" --token "$TOKEN" --name "$NAME" --labels "$LABELS" --work _work
./svc.sh install github-runner >/dev/null
./svc.sh start
echo RUNNER_READY
