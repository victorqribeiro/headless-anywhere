#!/bin/bash
# Tests for install.sh against fake nmcli/systemctl/python3 (tests/mock,
# tests/mock-install). Everything is installed under a temporary directory
# (HA_INSTALL_ROOT); nothing touches the real system, NetworkManager or
# network, and no Python packages are downloaded. Run: tests/test_install.sh
# shellcheck disable=SC2012  # venv names are generated, ls is fine
set -u
T=$(cd "$(dirname "$0")" && pwd)
INST=$T/../install.sh
SRC=$T/..
PASS=0 FAIL=0
ME=$(/usr/bin/id -un)

MOCKS=()
trap 'chmod -R u+w "${MOCKS[@]}" 2>/dev/null; rm -rf "${MOCKS[@]}"' EXIT
check() {  # description, then a test command
  local d=$1; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok   $d"; else FAIL=$((FAIL + 1)); echo "FAIL $d"; fi
}
profile() {  # name ssid autoconnect
  printf '{"connection.id":"%s","connection.uuid":"uuid-%s","connection.type":"802-11-wireless","802-11-wireless.ssid":"%s","connection.autoconnect":"%s","connection.autoconnect-priority":"0","connection.autoconnect-retries":"-1","connection.permissions":"","802-11-wireless-security.key-mgmt":"wpa-psk","802-11-wireless-security.psk-flags":"0","802-11-wireless-security.psk":"fixture-secret"}' \
    "$1" "$2" "$2" "$3" > "$MOCK/profiles/$1.json"
}
get() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$MOCK/profiles/$1.json" "$2"; }
# an installed older version, with its config
setup() {
  MOCK=$(mktemp -d); export MOCK; MOCKS+=("$MOCK")
  R=$MOCK/root LIB=$MOCK/root/usr/local/lib/headless-anywhere ETC=$MOCK/root/etc/headless-anywhere SBIN=$MOCK/root/usr/local/sbin
  mkdir -p "$MOCK/profiles" "$MOCK/units" "$MOCK/state" "$MOCK/log" "$LIB/venv/bin" "$ETC" "$SBIN"
  echo "old wifi-join" > "$SBIN/wifi-join"; echo "old portal" > "$LIB/portal_login.py"
  cat > "$ETC/config" <<EOF
FALLBACK="Phone Hotspot"
PORTAL_USER="$ME"
WIFI_IFACE=""
BROWSER="/bin/true"
STATE_DIR="$MOCK/state"
LOG_DIR="$MOCK/log"
RUNS_DIR="$MOCK/runs"
PORTAL_PROFILE="$MOCK/portal.json"
LIB_DIR="$LIB"
EOF
  chmod 644 "$ETC/config"; cp "$ETC/config" "$MOCK/config.before"
  profile "Phone Hotspot" PhoneAP yes; profile "Other Hotspot" OtherAP no; profile Home HomeNet yes
  printf 'PhoneAP\nHomeNet\n' > "$MOCK/scan"; echo "Phone Hotspot" > "$MOCK/current"
  export HA_INSTALL_ROOT=$R PATH=$T/mock-install:$T/mock:$PATH
}
untouched() {  # the installed version and its config are as before
  [ "$(cat "$SBIN/wifi-join")" = "old wifi-join" ] && [ "$(cat "$LIB/portal_login.py")" = "old portal" ] \
    && cmp -s "$ETC/config" "$MOCK/config.before" && [ -d "$LIB/venv" ] && [ ! -L "$LIB/venv" ]
}
no_leftovers() { [ ! -e "$LIB/.stage" ] && [ -z "$(ls -A "$LIB/venvs" 2>/dev/null)" ]; }

echo "== a failed health check installs nothing"
setup; echo 1 > "$MOCK/smoke_rc"
out=$("$INST" --fallback "Other Hotspot" --yes 2>&1 </dev/null); rc=$?
check "the browser does not start with the new version: exit 1" [ $rc = 1 ]
check "  ...says NOT READY and that nothing was installed" grep -q "Nothing was installed or changed" <<<"$out"
check "  ...the check used the new settings (the new fallback)" grep -q "fallback profile 'Other Hotspot'" <<<"$out"
check "  ...the installed files and config are untouched (FALLBACK not switched)" untouched
check "  ...no staged files or venvs are left behind" no_leftovers
check "  ...and no autoconnect setting changed" [ "$(get Home connection.autoconnect):$(get "Other Hotspot" connection.autoconnect)" = "yes:no" ]
setup; echo 1 > "$MOCK/pip_rc"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "pip fails: exit 1, nothing installed, nothing left behind" [ "$rc:$(untouched && no_leftovers && echo clean)" = "1:clean" ]

echo "== the policy, declined"
# the review's case: a new fallback, declined, with a guard timer already running
setup; touch "$MOCK/units/wifi-join-guard.timer"
out=$(echo n | "$INST" --fallback "Other Hotspot" 2>&1); rc=$?
check "declined: the install completes (exit 0)" [ $rc = 0 ]
check "  ...and the final status says it was NOT APPLIED" grep -q "were NOT APPLIED (you declined them)" <<<"$out"
check "  ...not the success line" [ "$(grep -c "policy is in place" <<<"$out")" = 0 ]
check "  ...the preview listed Home" grep -q "^      Home$" <<<"$out"
check "  ...no autoconnect setting changed" [ "$(get Home connection.autoconnect):$(get "Other Hotspot" connection.autoconnect)" = "yes:no" ]
check "  ...nothing saved as 'before' (nothing was changed)" [ ! -e "$ETC/autoconnect-before" ]
check "  ...the new files are installed" cmp -s "$SRC/bin/wifi-join" "$SBIN/wifi-join"
check "  ...but the config keeps the old fallback" cmp -s "$ETC/config" "$MOCK/config.before"
check "  ...and the guard timer is stopped" [ ! -e "$MOCK/units/wifi-join-guard.timer" ]
HA_CONFIG=$ETC/config "$SBIN/wifi-join" --guard >/dev/null 2>&1    # a guard check, had one run anyway
check "  ...a guard check afterwards keeps 'Phone Hotspot' as the fallback" [ "$(get "Phone Hotspot" connection.autoconnect):$(get "Other Hotspot" connection.autoconnect)" = "yes:no" ]
setup
out=$(echo n | "$INST" 2>&1); rc=$?
check "declined with the same fallback: config installed, policy NOT APPLIED" [ "$rc:$(grep -c "autoconnect policy is NOT APPLIED" <<<"$out")" = "0:1" ]

echo "== the policy, applied"
setup
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "--yes: exit 0, the policy is in place" [ "$rc:$(grep -c "policy is in place" <<<"$out")" = "0:1" ]
check "  ...Home no longer autoconnects" [ "$(get Home connection.autoconnect)" = no ]
check "  ...the fallback does, with priority 100" [ "$(get "Phone Hotspot" connection.autoconnect-priority)" = 100 ]
check "  ...what autoconnected before is saved" grep -qx "uuid-HomeNet:Home" "$ETC/autoconnect-before"
check "  ...wifi-join and the portal script are the new ones" [ "$(cmp -s "$SRC/bin/wifi-join" "$SBIN/wifi-join" && cmp -s "$SRC/lib/portal_login.py" "$LIB/portal_login.py" && echo same)" = same ]
check "  ...venv is a link to the checked venv" [ -L "$LIB/venv" ] && [ -x "$LIB/venv/bin/python" ]
check "  ...the old venv folder and the stage are gone" [ "$([ -e "$LIB/venv.old" ] || [ -e "$LIB/.stage" ] || echo gone)" = gone ]
check "  ...exactly one venv is kept" [ "$(ls "$LIB/venvs" | wc -l)" = 1 ]
check "  ...the portal profile is created where the config says" [ -e "$MOCK/portal.json" ]
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "running it again: policy already in place, still one venv" [ "$rc:$(grep -c "already in place" <<<"$out"):$(ls "$LIB/venvs" | wc -l)" = "0:1:1" ]

echo "== failures while replacing files"
setup; mkdir -p "$SBIN/wifi-join.d"; rm "$SBIN/wifi-join"; mv "$SBIN/wifi-join.d" "$SBIN/wifi-join"; touch "$SBIN/wifi-join/x"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "wifi-join can't be replaced: exit 1, says INCOMPLETE" [ "$rc:$(grep -c "update is INCOMPLETE" <<<"$out")" = "1:1" ]
check "  ...and the policy was not applied" [ "$(get Home connection.autoconnect)" = yes ]
setup; echo Home > "$MOCK/fail_modify"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "the policy can't be applied: exit 1, says so" [ "$rc:$(grep -c "policy could NOT be applied" <<<"$out")" = "1:1" ]
# review 05: NetworkManager stops answering for the final verification only
# (the check, the preview and the policy itself list the profiles first)
setup; echo 3 > "$MOCK/fail_list"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "the policy can't be verified: exit 1, says so" [ "$rc:$(grep -c "policy could NOT be applied or verified" <<<"$out")" = "1:1" ]
check "  ...not the success line" [ "$(grep -c "policy is in place" <<<"$out")" = 0 ]
check "  ...the verification really failed (the listing error is shown)" grep -q "could not list the NetworkManager profiles" <<<"$out"

echo "== refusals"
setup; echo "returning: test; 'Home' still holds wlan0, the guard keeps trying" > "$MOCK/state/run-x.state"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "a return still pending: refused, nothing changed" [ "$rc:$(untouched && echo same):$(grep -c "still pending" <<<"$out")" = "1:same:1" ]
# review 05: a return becomes pending while the operator reads the prompt
# (after the early check), and the operator declines a new fallback
setup; touch "$MOCK/units/wifi-join-guard.timer"
out=$( { for _ in $(seq 100); do grep -q -- --smoke "$MOCK/venv-python.log" 2>/dev/null && break; /usr/bin/sleep 0.1; done
         echo "returning: test; 'Home' still holds wlan0, the guard keeps trying" > "$MOCK/state/run-x.state"
         echo n; } | "$INST" --fallback "Other Hotspot" 2>&1); rc=$?
check "a return pending by the time of the commit: refused (exit 1)" [ $rc = 1 ]
check "  ...says so, and that nothing was installed" grep -q "became pending meanwhile.*Nothing was installed" <<<"$out"
check "  ...the installed files and config are untouched" untouched
check "  ...no staged files or venvs are left behind" no_leftovers
check "  ...the guard timer is still running" [ -e "$MOCK/units/wifi-join-guard.timer" ]
check "  ...and the run is still returning" grep -q "^returning:" "$MOCK/state/run-x.state"
setup; touch "$MOCK/units/wifi-join"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "a join is running: refused, nothing changed" [ "$rc:$(untouched && echo same)" = "1:same" ]
setup; rm "$ETC/config"
out=$("$INST" --yes 2>&1 </dev/null); rc=$?
check "first install without --fallback: usage error" [ $rc = 2 ]

echo
echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
