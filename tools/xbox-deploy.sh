#!/bin/sh
# Installs, launches and inspects Horizon on the console through the Xbox Device Portal.
#
#   XBOX=192.168.2.88 tools/xbox-deploy.sh state        what the console says about the package
#   XBOX=192.168.2.88 tools/xbox-deploy.sh install dist/Horizon-Xbox-0.4.9.0-x64.msix [cert.cer]
#   XBOX=192.168.2.88 tools/xbox-deploy.sh launch
#   XBOX=192.168.2.88 tools/xbox-deploy.sh logs [NAME]   list LocalState, or print one file
#   XBOX=<console> tools/xbox-deploy.sh stop
#   XBOX=<console> tools/xbox-deploy.sh uninstall
#   XBOX=<console> tools/xbox-deploy.sh procs      the console's HorizonXbox.exe processes
#   XBOX=<console> tools/xbox-deploy.sh killstale  kill a stale one (a refused launch)
#   XBOX=<console> tools/xbox-deploy.sh reboot     restart the console (still Developer Mode)
#   XBOX=<console> tools/xbox-deploy.sh shot [f.png]  screenshot the console
#
# The portal is HTTPS on port 11443 with the console's own certificate (curl -k). Reads need no
# credentials on this console; writes need the CSRF-Token cookie echoed in X-CSRF-Token.
set -eu

XBOX=${XBOX:-192.168.2.88}
NAME=${NAME:-Horizon.XboxSeriesS}
WORK=${WORK:-$(mktemp -d "${TMPDIR:-/tmp}/horizonxbox.XXXXXX")}
JAR=$WORK/cookies
BODY=$WORK/body
STATUS=$WORK/status
: >"$JAR"

case $XBOX in
  http://*|https://*) BASE=${XBOX%/} ;;
  *) BASE="https://$XBOX" ;;
esac
case ${BASE#*://} in
  *:*) ;;
  *) BASE="$BASE:11443" ;;
esac

csrf() {
  [ -f "$JAR" ] || return 0
  awk -F '\t' '$6 == "CSRF-Token" { token = $7 } END { if (token != "") print token }' "$JAR"
}

# portal METHOD PATH [curl args...]: body in $BODY, status in $STATUS.
portal() {
  method=$1
  path=$2
  shift 2
  if [ "$method" != GET ]; then
    [ -n "$(csrf)" ] || curl -sk -b "$JAR" -c "$JAR" -o /dev/null "$BASE/api/os/info" || true
    set -- -H "X-CSRF-Token: $(csrf)" "$@"
  fi
  curl -sk -b "$JAR" -c "$JAR" -X "$method" -o "$BODY" -w '%{http_code}' "$@" "$BASE$path" >"$STATUS"
  cat "$BODY"
}

b64() { printf '%s' "$1" | base64 | tr -d '\n'; }

packages() { portal GET /api/app/packagemanager/packages; }

# "<PackageFullName> <PackageRelativeId>" of the installed Horizon, if any.
found() {
  packages >/dev/null
  python3 - "$BODY" "$NAME" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
name = sys.argv[2]
for p in data.get("InstalledPackages", []):
    if p.get("Name") == name or (p.get("PackageFullName") or "").startswith(name + "_"):
        print(p.get("PackageFullName", ""), p.get("PackageRelativeId", ""))
        break
PY
}

localstate_at() { # $1 = full name, $2 = path under the package's LocalAppData
  printf 'knownfolderid=LocalAppData&packagefullname=%s&path=%%5C%s' "$1" "$2"
}

localstate() { localstate_at "$1" LocalState; }

# The game's own log: the newest rolled archive (LocalState\logs\<date>-N.log.gz) if any, else the
# live logs\latest.log.
gamelog() { # $1 = full name
  portal GET "/api/filesystem/apps/files?$(localstate_at "$1" 'LocalState%5Clogs')" >/dev/null
  name=$(python3 - "$BODY" <<'PY'
import json, sys
items = json.load(open(sys.argv[1])).get("Items", [])
logs = sorted(i["Name"] for i in items if i["Name"].endswith(".log.gz"))
if logs:
    print(logs[-1])
elif any(i["Name"] == "latest.log" for i in items):
    print("latest.log")
PY
)
  [ -n "$name" ] || { echo "no logs in LocalState\\logs" >&2; return 1; }
  echo "== $name =="
  curl -sk -m 60 -o "$WORK/$name" "$BASE/api/filesystem/apps/file?$(localstate_at "$1" 'LocalState%5Clogs')&filename=$name"
  case $name in
    *.gz) gunzip -c "$WORK/$name" ;;
    *) cat "$WORK/$name" ;;
  esac
}

# The PIDs of the console's HorizonXbox.exe processes. A launch refused with 0x80070BFD/0x80070BFE
# is one of these: a start that died before the view ran leaves a record behind that blocks the
# next start, and only killing the process (or a reboot) clears it.
horizon_pids() {
  portal GET /api/resourcemanager/processes >/dev/null
  python3 - "$BODY" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1])).get("Processes", []):
    if p.get("ImageName", "").lower() == "horizonxbox.exe":
        print(p.get("ProcessId"))
PY
}

case ${1:-} in
procs)
  portal GET /api/resourcemanager/processes >/dev/null
  python3 - "$BODY" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1])).get("Processes", []):
    if "horizon" in p.get("ImageName", "").lower():
        print(p.get("ImageName"), p.get("ProcessId"), "running" if p.get("IsRunning") else "stale",
              "%.1f MB" % (p.get("PrivateWorkingSet", 0) / 1048576))
PY
  ;;
killstale)
  found=0
  for pid in $(horizon_pids); do
    found=1
    portal DELETE "/api/taskmanager/process?pid=$pid" >/dev/null
    echo "kill $pid: $(cat "$STATUS")"
  done
  [ "$found" = 1 ] || echo "no HorizonXbox.exe process"
  ;;
reboot)
  # Clears a wedged title (and its stale process) that no kill reaches. Stays in Developer Mode:
  # this restarts the console, it never changes the mode. The portal's answer is a dropped
  # connection (curl reports 000), so nothing is checked here; the loop below waits for it back.
  portal POST /api/control/restart -H "Content-Length: 0" -d "" >/dev/null 2>&1 || true
  echo "reboot sent; waiting for the portal"
  for _ in $(seq 1 60); do
    sleep 5
    if curl -sk -m 5 -o /dev/null "$BASE/api/os/info"; then echo "portal answered"; exit 0; fi
  done
  echo "portal did not come back" >&2
  exit 1
  ;;
shot)
  # The only way to see what a title that reports nothing is doing. The portal renders it with its
  # own D3D device, so it can answer "Failed to take screenshot" (DXGI_ERROR_DEVICE_REMOVED) while
  # a fullscreen swapchain owns the display; try again a moment later.
  out=${2:-$WORK/screenshot.png}
  for _ in 1 2 3; do
    portal GET "/ext/screenshot?download=true&hdr=false" >/dev/null
    [ "$(cat "$STATUS")" = 200 ] && break
    echo "screenshot refused ($(cat "$BODY")); trying again" >&2
    sleep 5
  done
  if [ "$(cat "$STATUS")" != 200 ]; then echo "screenshot refused: $(cat "$BODY")" >&2; exit 1; fi
  cp "$BODY" "$out"
  echo "screenshot: $out"
  ;;
state)
  portal GET /api/app/packagemanager/state >/dev/null
  echo "state: $(cat "$STATUS") $(cat "$BODY")"
  echo "installed: $(found)"
  ;;
install)
  pkg=${2:?msix path}
  cer=${3:-}
  path="/api/app/packagemanager/package?package=$(basename "$pkg")"
  if [ -n "$cer" ]; then
    portal POST "$path" -F "$(basename "$pkg")=@$pkg" -F "$(basename "$cer")=@$cer" >/dev/null
  else
    portal POST "$path" -F "$(basename "$pkg")=@$pkg" >/dev/null
  fi
  echo "upload: $(cat "$STATUS")"
  case $(cat "$STATUS") in
    200|202|204) ;;
    *) echo "install refused: $(cat "$BODY")" >&2; exit 1 ;;
  esac
  while :; do
    portal GET /api/app/packagemanager/state >/dev/null
    [ "$(cat "$STATUS")" = 204 ] || break
    sleep 2
  done
  echo "install: $(cat "$STATUS") $(cat "$BODY")"
  echo "installed: $(found)"
  ;;
launch)
  read -r full aumid <<EOF
$(found)
EOF
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; exit 1; }
  portal POST "/api/taskmanager/app?appid=$(b64 "$aumid")&package=$(b64 "$full")" \
    -H "Content-Length: 0" -d "" >/dev/null
  echo "launch: $(cat "$STATUS") $(cat "$BODY")"
  ;;
stop)
  read -r full _ <<EOF
$(found)
EOF
  portal DELETE "/api/taskmanager/app?package=$(b64 "$full")&forcestop=yes" >/dev/null
  echo "stop: $(cat "$STATUS") $(cat "$BODY")"
  ;;
uninstall)
  # Frees the previous package before installing a new one: the console answers an install with
  # 0x80070070 ("There is not enough space on the disk") when the old copy is still there.
  read -r full _ <<EOF
$(found)
EOF
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; exit 1; }
  portal DELETE "/api/app/packagemanager/package?package=$full" >/dev/null
  echo "uninstall: $(cat "$STATUS") $(cat "$BODY")"
  ;;
gamelog)
  read -r full _ <<EOF
$(found)
EOF
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; exit 1; }
  gamelog "$full"
  ;;
logs)
  read -r full _ <<EOF
$(found)
EOF
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; exit 1; }
  if [ -n "${2:-}" ]; then
    portal GET "/api/filesystem/apps/file?$(localstate "$full")&filename=$2"
    echo
    echo "read: $(cat "$STATUS")"
  else
    portal GET "/api/filesystem/apps/files?$(localstate "$full")"
    echo
    echo "list: $(cat "$STATUS")"
  fi
  ;;
switch)
  # A switch the Device Portal can flip: it creates and deletes folders in LocalState but cannot
  # write files, so `switch no-keepalive on` makes LocalState\no-keepalive (off removes it). The
  # game reads them before its threads start (xbox_main.rs), so flip and relaunch.
  name=${2:-}
  want=${3:-on}
  [ -n "$name" ] || { echo "usage: switch NAME [on|off]" >&2; exit 2; }
  read -r full _ <<EOF
$(found)
EOF
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; exit 1; }
  [ "$(csrf)" ] || curl -sk -b "$JAR" -c "$JAR" -o /dev/null "$BASE/api/os/info" || true
  case $want in
    on)
      portal POST /api/filesystem/app/folder -H "Content-Type: application/json" \
        -d "{\"knownfolderid\":\"LocalAppData\",\"packagefullname\":\"$full\",\"path\":\"\\\\$name\"}" >/dev/null
      echo "switch $name on: $(cat "$STATUS") $(cat "$BODY")"
      ;;
    off)
      portal DELETE "/api/filesystem/app/folder?$(localstate "$full")&name=$name" >/dev/null
      echo "switch $name off: $(cat "$STATUS") $(cat "$BODY")"
      ;;
    *) echo "want on or off" >&2; exit 2 ;;
  esac
  ;;
*)
  sed -n '2,20p' "$0"
  exit 2
  ;;
esac
