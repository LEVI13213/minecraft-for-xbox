#!/usr/bin/env bash
# Automated overnight test matrix for Horizon on Xbox
# Based on Gemini's strategy

set -euo pipefail

XBOX="${XBOX:-10.77.32.29}"
BASE="https://${XBOX}:11443"
NAME="Horizon.XboxSeriesS"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/horizonxbox.XXXXXX")
JAR="$WORK/cookies"
BODY="$WORK/body"
STATUS="$WORK/status"

# Test profiles
PROFILES=(
  "baseline"
  "perf_low"
  "perf_high"
  "vanillaplus"
  "fantasy"
)

# Ensure results directory
mkdir -p results

# Helper: get CSRF token
get_csrf() {
  [ -f "$JAR" ] || return 0
  awk -F '\t' '$6 == "CSRF-Token" { token = $7 } END { if (token != "") print token }' "$JAR"
}

# Helper: portal request
portal() {
  local method="$1"
  local path="$2"
  shift 2
  if [ "$method" != GET ]; then
    [ -n "$(get_csrf)" ] || curl -sk -b "$JAR" -c "$JAR" -o /dev/null "$BASE/api/os/info" || true
    set -- -H "X-CSRF-Token: $(get_csrf)" "$@"
  fi
  curl -sk -b "$JAR" -c "$JAR" -X "$method" -o "$BODY" -w '%{http_code}' "$@" "$BASE$path" >"$STATUS"
  cat "$BODY"
}

# Helper: find installed package
find_package() {
  portal GET /api/app/packagemanager/packages >/dev/null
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

# Helper: upload file to LocalState
upload_file() {
  local full="$1"
  local relpath="$2"
  local filepath="$3"
  local filename=$(basename "$filepath")
  local encoded_path=$(python3 -c "import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1]))" "$relpath")
  portal POST "/api/filesystem/apps/file?knownfolderid=LocalAppData&packagefullname=$full&path=$encoded_path&filename=$filename" \
    -F "$filename=@$filepath" >/dev/null
  echo "upload $filename: $(cat "$STATUS")"
}

# Helper: launch game
launch_game() {
  local full aumid
  read -r full aumid <<<"$(find_package)"
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; return 1; }
  python3 -c "import base64, sys; print(base64.b64encode(sys.argv[1].encode()).decode().rstrip('='))" "$aumid" > "$WORK/aumid.b64"
  python3 -c "import base64, sys; print(base64.b64encode(sys.argv[1].encode()).decode().rstrip('='))" "$full" > "$WORK/full.b64"
  local aumid_b64=$(cat "$WORK/aumid.b64")
  local full_b64=$(cat "$WORK/full.b64")
  portal POST "/api/taskmanager/app?appid=$aumid_b64&package=$full_b64" \
    -H "Content-Length: 0" -d "" >/dev/null
  echo "launch: $(cat "$STATUS") $(cat "$BODY")"
}

# Helper: kill stale
kill_stale() {
  portal GET /api/taskmanager/apps >/dev/null
  python3 - "$BODY" "$NAME" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
name = sys.argv[2]
for app in data.get("Apps", []):
    if name in app.get("PackageFullName", ""):
        print(app.get("ProcessId", ""))
PY
  # Note: actual kill would need process ID
  echo "killstale: check running processes"
}

# Helper: get gamelog
get_gamelog() {
  local full
  read -r full _ <<<"$(find_package)"
  [ -n "${full:-}" ] || { echo "$NAME is not installed" >&2; return 1; }
  portal GET "/api/filesystem/apps/files?knownfolderid=LocalAppData&packagefullname=$full&path=%5Clogs" >/dev/null
  local name=$(python3 - "$BODY" <<'PY'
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
  curl -sk -m 60 -o "$WORK/$name" "$BASE/api/filesystem/apps/file?knownfolderid=LocalAppData&packagefullname=$full&path=%5Clogs&filename=$name"
  case $name in
    *.gz) gunzip -c "$WORK/$name" ;;
    *) cat "$WORK/$name" ;;
  esac
}

# Helper: get memory usage
get_memory() {
  local full
  read -r full _ <<<"$(find_package)"
  [ -n "${full:-}" ] || return 1
  portal GET /api/resourcemanager/processes >/dev/null
  python3 - "$BODY" "$full" <<'PY'
import json, sys, re
data = json.load(open(sys.argv[1]))
pkg = sys.argv[2]
for proc in data.get("Processes", []):
    if pkg in proc.get("PackageFullName", ""):
        ws = proc.get("WorkingSetSize", 0)
        print(f"WorkingSetSize: {ws} ({ws/1024/1024:.1f} MB)")
        break
PY
}

# Main test loop
echo "Starting overnight test matrix..."
echo "Xbox: $XBOX"
echo "Profiles: ${PROFILES[*]}"

# Initialize cookie jar
curl -sk -b "$JAR" -c "$JAR" -o /dev/null "$BASE/api/os/info"

for profile in "${PROFILES[@]}"; do
  echo ""
  echo "=== Testing profile: $profile ==="
  
  # Kill any stale processes
  ./tools/xbox-deploy.sh killstale || true
  sleep 2
  
  # Upload profile configs
  if [ -f "profiles/$profile/options.txt" ]; then
    upload_file "$(find_package | awk '{print $1}')" "options.txt" "profiles/$profile/options.txt"
  fi
  if [ -f "profiles/$profile/horizon-graphics.txt" ]; then
    upload_file "$(find_package | awk '{print $1}')" "horizon-graphics.txt" "profiles/$profile/horizon-graphics.txt"
  fi
  
  # Launch game
  launch_game
  sleep 15
  
  # Monitor for 60 seconds (12 polls * 5s)
  for i in $(seq 1 12); do
    get_memory >> "results/${profile}_ram.log" 2>&1 || true
    sleep 5
  done
  
  # Get gamelog
  get_gamelog > "results/${profile}.log"
  
  # Stop game
  ./tools/xbox-deploy.sh stop || true
  sleep 2
done

echo ""
echo "Test matrix complete. Results in results/"
ls -la results/
