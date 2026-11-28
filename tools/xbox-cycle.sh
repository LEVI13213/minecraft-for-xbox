#!/bin/sh
# One deploy-and-look cycle against the console: fetch the newest build.sh artifact, install it,
# launch it, wait, then print the three logs that say how far the start got.
#
#   XBOX=10.133.171.29 tools/xbox-cycle.sh [run-id]
#
# Needs an authenticated `gh` and a console reachable on the Device Portal port (11443).
set -eu

XBOX=${XBOX:-10.133.171.29}
REPO=${REPO:-LEVI13213/minecraft-for-xbox}
MSIX_DIR=${MSIX_DIR:-$HOME/Downloads/horizon-xbox-msix}
HERE=$(cd "$(dirname "$0")" && pwd)

run=${1:-}
if [ -z "$run" ]; then
  run=$(gh run list --repo "$REPO" --workflow=build.yml --limit 1 --json databaseId --jq '.[0].databaseId')
fi
echo "run: $run"

work=$(mktemp -d "${TMPDIR:-/tmp}/xboxcycle.XXXXXX")
gh run download "$run" --repo "$REPO" -D "$work"
mkdir -p "$MSIX_DIR"
cp "$work"/horizon-xbox-msix/* "$MSIX_DIR"/
msix=$(ls "$MSIX_DIR"/*.msix | head -1)
cer=$(ls "$MSIX_DIR"/*.cer | head -1)
echo "package: $msix"

XBOX=$XBOX "$HERE/xbox-deploy.sh" stop >/dev/null 2>&1 || true
XBOX=$XBOX "$HERE/xbox-deploy.sh" uninstall >/dev/null 2>&1 || true
XBOX=$XBOX "$HERE/xbox-deploy.sh" install "$msix" "$cer"
XBOX=$XBOX "$HERE/xbox-deploy.sh" launch
sleep 15

echo "=== horizon-xbox-shell.log ==="
XBOX=$XBOX "$HERE/xbox-deploy.sh" logs horizon-xbox-shell.log 2>/dev/null | tail -60
echo "=== LocalState ==="
XBOX=$XBOX "$HERE/xbox-deploy.sh" logs 2>/dev/null | tail -5
echo "=== latest.log ==="
XBOX=$XBOX "$HERE/xbox-deploy.sh" gamelog 2>/dev/null | tail -60
echo "=== panic.log ==="
XBOX=$XBOX "$HERE/xbox-deploy.sh" logs panic.log 2>/dev/null | tail -30
