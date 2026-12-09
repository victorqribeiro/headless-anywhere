#!/bin/bash
# shellcheck disable=SC2012  # run directory names are generated, ls is fine
# Tests for bin/wifi-join against fake nmcli/systemctl/curl (tests/mock).
# Safe to run anywhere, as a normal user: nothing touches the real
# NetworkManager, systemd or network. Run: tests/test_wifi_join.sh
#
# The mocks only simulate NetworkManager and systemd. These tests show the
# decisions wifi-join makes; they cannot show that recovery works on real
# hardware (see "Tested versus untested" in README.md).
set -u
T=$(cd "$(dirname "$0")" && pwd)
WJ=$T/../bin/wifi-join
PASS=0 FAIL=0
ME=$(/usr/bin/id -un)

MOCKS=()
trap 'rm -rf "${MOCKS[@]}"' EXIT
setup() {
  MOCK=$(mktemp -d); export MOCK; MOCKS+=("$MOCK")
  mkdir -p "$MOCK/profiles" "$MOCK/units" "$MOCK/lib/venv/bin" "$MOCK/runs" "$MOCK/state" "$MOCK/log"
  cat > "$MOCK/config" <<EOF
FALLBACK="Phone Hotspot"
PORTAL_USER="$ME"
WIFI_IFACE=""
BROWSER="chrome"
RUNS_DIR="$MOCK/runs"
STATE_DIR="$MOCK/state"
LOG_DIR="$MOCK/log"
LIB_DIR="$MOCK/lib"
PORTAL_PROFILE="$MOCK/portal.json"
EOF
  chmod 644 "$MOCK/config"
  export HA_CONFIG=$MOCK/config PATH=$T/mock:$PATH
  touch "$MOCK/lib/portal_login.py"
  # fake portal login: records its arguments and HA_* environment, exits $MOCK/portal_rc
  cat > "$MOCK/lib/venv/bin/python" <<'EOF'
#!/bin/bash
[ "${1:-}" = -c ] && exit 0
case "$*" in *--smoke*) echo "browser 1.0"; exit "$(cat "$MOCK/smoke_rc" 2>/dev/null || echo 0)" ;; esac
{ echo "ARGS: $*"; env | grep '^HA_' | sort; } >> "$MOCK/portal.log"
rc=$(cat "$MOCK/portal_rc" 2>/dev/null || echo 1)
[ "$rc" = 0 ] && : > "$MOCK/offline"
exit "$rc"
EOF
  chmod 755 "$MOCK/lib/venv/bin/python"
  profile "Phone Hotspot" "PhoneAP" yes 0 -1
  profile "Home" "HomeNet" yes 0 -1
  printf 'PhoneAP\nHomeNet\nHotelGuest\nCafe\nOtherSSID\n' > "$MOCK/scan"
  echo "Phone Hotspot" > "$MOCK/current"
}
profile() {  # name ssid autoconnect priority retries
  printf '{"connection.id":"%s","connection.uuid":"uuid-%s","connection.type":"802-11-wireless","802-11-wireless.ssid":"%s","connection.autoconnect":"%s","connection.autoconnect-priority":"%s","connection.autoconnect-retries":"%s","connection.permissions":"","802-11-wireless-security.key-mgmt":"wpa-psk","802-11-wireless-security.psk-flags":"0","802-11-wireless-security.psk":"fixture-secret"}' \
    "$1" "$2" "$2" "$3" "$4" "$5" > "$MOCK/profiles/$1.json"
}
modprof() {  # file-name key value
  python3 -c 'import json,sys; p,k,v=sys.argv[1:]; d=json.load(open(p)); d[k]=v; json.dump(d,open(p,"w"))' \
    "$MOCK/profiles/$1.json" "$2" "$3"
}
get() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$MOCK/profiles/$1.json" "$2"; }
check() {  # description, then a test command
  local d=$1; shift
  if "$@"; then PASS=$((PASS + 1)); echo "ok   $d"; else FAIL=$((FAIL + 1)); echo "FAIL $d"; fi
}
has() { grep -q -- "$2" "$1" 2>/dev/null; }
lacks() { ! grep -q -- "$2" "$1" 2>/dev/null; }
lastrun() { ls -1 "$MOCK/log" | tail -1; }
lastlog() { cat "$MOCK/log/$(lastrun)/join.log"; }
detached() { HA_RUN=$(lastrun) HA_DETACHED=1 "$WJ" "$@" >/dev/null 2>&1; }
no_hotspot() { grep -v PhoneAP "$MOCK/scan" > "$MOCK/scan.new"; mv "$MOCK/scan.new" "$MOCK/scan"; }
cur() { cat "$MOCK/current"; }

echo "== read-only check"
setup
out=$("$WJ" --check 2>&1); rc=$?
check "--check passes on a sane setup" [ $rc = 0 ]
check "--check warns that another profile autoconnects" grep -q "other Wi-Fi profile(s) autoconnect" <<<"$out"
check "--check starts the browser" grep -q "browser starts as" <<<"$out"
modprof "Phone Hotspot" 802-11-wireless-security.psk-flags 1
modprof "Phone Hotspot" connection.permissions user:alice
out=$("$WJ" --check 2>&1); rc=$?
check "--check fails when the hotspot password is in a user keyring" grep -q "psk-flags=1" <<<"$out"
check "--check fails when the hotspot is restricted to one user" grep -q "restricted to 'user:alice'" <<<"$out"
check "--check exits non-zero on errors" [ $rc != 0 ]
out=$(MOCK_UID=1000 "$WJ" --check 2>&1)
check "--check without sudo, as the portal user, still starts the browser" grep -q "browser starts as" <<<"$out"
sed -i 's/^PORTAL_USER=.*/PORTAL_USER="root"/' "$MOCK/config"
out=$(MOCK_UID=1000 "$WJ" --check 2>&1)
check "--check without sudo, as another user, says the browser was not tested" grep -q "browser start not tested" <<<"$out"
setup; echo 1 > "$MOCK/smoke_rc"
out=$("$WJ" --check 2>&1); rc=$?
check "--check fails when the browser does not start" grep -q "browser does not start" <<<"$out"
check "  ...exit non-zero" [ $rc != 0 ]
setup; echo "10 (unmanaged)" > "$MOCK/devstate"
out=$("$WJ" --check 2>&1)
check "auto-detection ignores a Wi-Fi device NetworkManager does not manage" grep -q "no Wi-Fi interface managed" <<<"$out"
echo 'WIFI_IFACE=wlan0' >> "$MOCK/config"
out=$("$WJ" --check 2>&1); rc=$?
check "--check fails on an unmanaged interface" grep -q "not managed by NetworkManager" <<<"$out"
check "  ...exit non-zero" [ $rc != 0 ]

echo "== configuration safety"
setup
chmod 666 "$MOCK/config"
out=$("$WJ" --status 2>&1)
check "refuses a config writable by others" grep -q "not writable by group or others" <<<"$out"
chmod 644 "$MOCK/config"
out=$(MOCK_STAT_UID=4242 "$WJ" --status 2>&1)
check "refuses a config owned by another user" grep -q "must be owned by root" <<<"$out"
out=$(MOCK_UID=1000 MOCK_STAT_UID=1000 "$WJ" Cafe 2>&1)
check "changing networks needs root" grep -q "run with sudo" <<<"$out"

echo "== refusals before anything changes"
setup
out=$("$WJ" HotelGuest --nmae x 2>&1); rc=$?
check "a mistyped option fails at once (exit 2)" [ $rc = 2 ]
check "  ...and starts nothing" [ ! -e "$MOCK/systemd-run.log" ]
out=$("$WJ" PhoneAP 2>&1)
check "refuses to 'join' the fallback's own SSID" grep -q "is the fallback network" <<<"$out"
out=$("$WJ" "Phone Hotspot" 2>&1)
check "refuses to 'join' the fallback profile by name" grep -q "is the fallback network" <<<"$out"
rm "$MOCK/profiles/Phone Hotspot.json"
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "refuses to leave when the fallback profile is missing" grep -q "not safe to rely on" <<<"$out"
check "  ...exit 1" [ $rc = 1 ]
check "  ...starts nothing" [ ! -e "$MOCK/systemd-run.log" ]
check "  ...and creates no profile" [ ! -e "$MOCK/profiles/HotelGuest.json" ]

# the review's case: --check failed but join went ahead
setup
modprof "Phone Hotspot" 802-11-wireless-security.psk-flags 1
modprof "Phone Hotspot" connection.permissions user:alice
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "join refuses a fallback whose password lives in a user keyring" grep -q "psk-flags=1" <<<"$out"
check "join refuses a fallback restricted to one user" grep -q "restricted to 'user:alice'" <<<"$out"
check "  ...exit 1" [ $rc = 1 ]
check "  ...nothing started" [ ! -e "$MOCK/systemd-run.log" ]
check "  ...autoconnect policy untouched" [ "$(get Home connection.autoconnect)" = yes ]
setup
profile "Dup" PhoneAP yes 0 -1; modprof Dup connection.id "Phone Hotspot"; modprof Dup connection.uuid uuid-dup
out=$("$WJ" HotelGuest 2>&1)
check "join refuses two profiles with the fallback's name" grep -q "several profiles are named 'Phone Hotspot'" <<<"$out"
setup; echo "20 (unavailable)" > "$MOCK/devstate"
out=$("$WJ" HotelGuest 2>&1)
check "join refuses when the Wi-Fi is unavailable" grep -q "unavailable" <<<"$out"
setup; modprof "Phone Hotspot" connection.interface-name wlan9
out=$("$WJ" HotelGuest 2>&1)
check "join refuses a fallback bound to another interface" grep -q "bound to interface 'wlan9'" <<<"$out"

setup; echo wifi-join-guard.timer > "$MOCK/fail_run"
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "guard start fails -> join refuses" grep -q "guard timer did not start" <<<"$out"
check "  ...exit 1" [ $rc = 1 ]
check "  ...no join unit" lacks "$MOCK/systemd-run.log" "--unit=wifi-join .*HotelGuest"
check "  ...still on the fallback" [ "$(cur)" = "Phone Hotspot" ]

setup; profile Office OfficeNet yes 0 -1; echo Home > "$MOCK/fail_modify"
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "a failed autoconnect write is reported" grep -q "could not turn off autoconnect on 'Home'" <<<"$out"
check "  ...the later write still happened" [ "$(get Office connection.autoconnect)" = no ]
check "  ...and join refuses anyway (exit 1, no unit)" [ "$rc:$([ -e "$MOCK/systemd-run.log" ] && echo started)" = "1:" ]

setup; profile HotelGuest OtherSSID no -100 -1
out=$("$WJ" HotelGuest 2>&1)
check "refuses a profile named like the SSID but for another SSID" grep -q "is for SSID 'OtherSSID'" <<<"$out"

setup
exec 8>"$MOCK/state/lock"; flock 8
out=$("$WJ" HotelGuest 2>&1)
exec 8>&-
check "a second switch command is refused while one runs" grep -q "another wifi-join command is running" <<<"$out"

echo "== join: preparation"
setup
out=$("$WJ" HotelGuest --psk 's3cret pass' --room 1234 --email a@example.com --name 'Ann Example' 2>&1); rc=$?
check "join returns 0 after starting the unit" [ $rc = 0 ]
check "  ...and prints the run name" grep -q "^RUN $(lastrun)$" <<<"$out"
check "fallback forced to autoconnect yes" [ "$(get "Phone Hotspot" connection.autoconnect)" = yes ]
check "fallback priority 100" [ "$(get "Phone Hotspot" connection.autoconnect-priority)" = 100 ]
check "fallback retries unlimited (0)" [ "$(get "Phone Hotspot" connection.autoconnect-retries)" = 0 ]
check "other Wi-Fi profiles stop autoconnecting" [ "$(get Home connection.autoconnect)" = no ]
check "new profile: autoconnect off" [ "$(get HotelGuest connection.autoconnect)" = no ]
check "new profile: priority -100" [ "$(get HotelGuest connection.autoconnect-priority)" = -100 ]
check "new profile: permanent MAC" [ "$(get HotelGuest 802-11-wireless.cloned-mac-address)" = permanent ]
check "new profile: password saved" [ "$(get HotelGuest 802-11-wireless-security.psk)" = "s3cret pass" ]
check "guard timer started" has "$MOCK/systemd-run.log" "--unit=wifi-join-guard --on-active=6min --on-unit-active=2min"
check "  ...with the same config" has "$MOCK/systemd-run.log" "--unit=wifi-join-guard .*-E HA_CONFIG=$MOCK/config"
check "join unit started with the SSID" has "$MOCK/systemd-run.log" "--unit=wifi-join .* HotelGuest$"
check "join unit has a stop deadline" has "$MOCK/systemd-run.log" "--unit=wifi-join .*TimeoutStopSec="
check "the unit gets its run name" has "$MOCK/systemd-run.log" "HA_RUN=$(lastrun)"
check "no password in the unit command line" lacks "$MOCK/systemd-run.log" "s3cret"
check "no e-mail in the unit command line" lacks "$MOCK/systemd-run.log" "a@example.com"
REQ=$MOCK/state/request-$(lastrun)
check "per-run request file is private (0600)" [ "$(/usr/bin/stat -c %a "$REQ")" = 600 ]
check "request file has the portal details" has "$REQ" "a@example.com"
check "request file has no password" lacks "$REQ" "s3cret"
check "run state: joining" [ "$("$WJ" --result "$(lastrun)")" = joining ]
check "log directory is root-only (0700)" [ "$(/usr/bin/stat -c %a "$MOCK/log")" = 700 ]
check "still on the fallback (nothing switched yet)" [ "$(cur)" = "Phone Hotspot" ]
rm -f "$MOCK/units/wifi-join"
"$WJ" HotelGuest --psk 'corrected' >/dev/null 2>&1
check "a second --psk updates the saved password" [ "$(get HotelGuest 802-11-wireless-security.psk)" = corrected ]
check "  ...in a run of its own" [ "$(ls -1 "$MOCK/log" | wc -l)" = 2 ]

echo "== join: detached run"
setup
"$WJ" HotelGuest --room 1234 --email a@example.com --test 1 >/dev/null 2>&1
detached HotelGuest
check "request file is consumed" [ ! -e "$MOCK/state/request-$(lastrun)" ]
check "no portal needed: logs already online" grep -q "no portal: already online" <<<"$(lastlog)"
check "test mode then back to the fallback" grep -q "back to the fallback network" <<<"$(lastlog)"
check "  ...and the fallback is active again" [ "$(cur)" = "Phone Hotspot" ]
check "run state: ended, with the result" grep -q "^ended: online on 'HotelGuest'; test mode ended; back on the fallback" <<<"$("$WJ" --result "$(lastrun)")"
check "  ...--result exits 3 for an ended run" [ "$("$WJ" --result "$(lastrun)" >/dev/null; echo $?)" = 3 ]

setup
echo HotelGuest > "$MOCK/offline"; echo 0 > "$MOCK/portal_rc"
"$WJ" HotelGuest --room 1234 --email a@example.com --name 'Ann Example' --test 1 >/dev/null 2>&1
detached HotelGuest
check "captive portal: login runs and gets online" grep -q "ONLINE on 'HotelGuest'" <<<"$(lastlog)"
check "portal details reach the browser via the environment" has "$MOCK/portal.log" "HA_EMAIL=a@example.com"
check "  ...room too" has "$MOCK/portal.log" "HA_ROOM=1234"
check "  ...but not via its command line" lacks "$MOCK/portal.log" "ARGS:.*a@example.com"
check "the browser gets the Wi-Fi interface" has "$MOCK/portal.log" "HA_IFACE=wlan0"
check "the browser sandbox is on by default" has "$MOCK/portal.log" "HA_SANDBOX=yes"
check "the browser writes its own screenshots under RUNS_DIR" has "$MOCK/portal.log" "ARGS:.*--out $MOCK/runs/$(lastrun)"

setup
echo HotelGuest > "$MOCK/offline"; echo 1 > "$MOCK/portal_rc"
"$WJ" HotelGuest >/dev/null 2>&1; detached HotelGuest
check "portal login fails -> back to the fallback" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and says where the screenshots are" grep -q "portal login failed (see $MOCK/runs/" <<<"$(lastlog)"

setup
echo HotelGuest > "$MOCK/fail_up"
"$WJ" HotelGuest >/dev/null 2>&1; detached HotelGuest
check "association fails -> clear message" grep -q "could not join 'HotelGuest'" <<<"$(lastlog)"
check "  ...and back to the fallback" [ "$(cur)" = "Phone Hotspot" ]
check "  ...activations are time-bounded (nmcli -w)" has "$MOCK/nmcli.log" "^-w [0-9]* con up uuid"

setup
echo 0 > "$MOCK/portal_rc"
"$WJ" HotelGuest >/dev/null 2>&1
# online at first; goes offline during the watch, and the portal no longer helps
( detached HotelGuest ) &
pid=$!
for _ in $(seq 50); do grep -q "ONLINE on" "$MOCK/log/$(lastrun)/join.log" 2>/dev/null && break; /usr/bin/sleep 0.1; done
echo 1 > "$MOCK/portal_rc"; echo HotelGuest > "$MOCK/offline"
wait $pid
check "watch: offline -> one portal retry -> gives up" grep -q "gave up on 'HotelGuest'" <<<"$(lastlog)"
check "  ...retried the portal once" grep -q "re-running portal login" <<<"$(lastlog)"
check "  ...and is back on the fallback" [ "$(cur)" = "Phone Hotspot" ]

setup
echo Cafe > "$MOCK/current"; profile Cafe Cafe no -100 -1; echo stopping > "$MOCK/sysstate"
out=$("$WJ" --fallback 2>&1)
check "during shutdown it does not fight NetworkManager" grep -q "shutting down: not switching" <<<"$out"
check "  ...and does not try to switch" lacks "$MOCK/nmcli.log" "con up"

echo "== provisional join (--confirm-within)"
setup
"$WJ" HotelGuest --confirm-within 1 >/dev/null 2>&1
R=$(lastrun)
( detached HotelGuest ) & pid=$!
for _ in $(seq 50); do [ "$("$WJ" --result "$R")" = online ] && break; /usr/bin/sleep 0.1; done
out=$("$WJ" --confirm "$R" 2>&1)
check "--confirm accepts an online run" grep -q "confirmed: $R" <<<"$out"
for _ in $(seq 50); do grep -q "confirmed over SSH" "$MOCK/log/$R/join.log" && break; /usr/bin/sleep 0.1; done
check "  ...and the run logs it" grep -q "confirmed over SSH" "$MOCK/log/$R/join.log"
echo HotelGuest > "$MOCK/offline"; echo 1 > "$MOCK/portal_rc"   # let the watch loop end
wait $pid
out=$(MOCK_UID=1000 "$WJ" --confirm "$R" 2>&1)
check "--confirm needs root" grep -q "run with sudo" <<<"$out"

setup
"$WJ" HotelGuest --confirm-within 1 --test 5 >/dev/null 2>&1
R=$(lastrun)
# fake date: +%s jumps 10 minutes on every call, so the deadline passes at once
mkdir -p "$MOCK/bin"
# shellcheck disable=SC2016  # the fake script's own expansions
printf '%s\n' '#!/bin/bash' \
  '[ "$1" = +%s ] && { n=$(cat "$MOCK/clock" 2>/dev/null || echo 1000000); echo $((n + 600)) > "$MOCK/clock"; echo $((n + 600)); exit; }' \
  'exec /usr/bin/date "$@"' > "$MOCK/bin/date"
chmod 755 "$MOCK/bin/date"
PATH=$MOCK/bin:$PATH detached HotelGuest
check "unconfirmed provisional join goes back to the fallback" grep -q "not confirmed within 1 min" <<<"$(lastlog)"
check "  ...and is on the fallback" [ "$(cur)" = "Phone Hotspot" ]
check "  ...a late --confirm says it ended (exit 3)" [ "$("$WJ" --confirm "$R" >/dev/null 2>&1; echo $?)" = 3 ]

echo "== deadlines the guard enforces (worker dead or hung)"
online_run() {  # a run that got online on HotelGuest; $1 = info lines to add
  "$WJ" HotelGuest "${@:2}" >/dev/null 2>&1
  R=$(lastrun); echo HotelGuest > "$MOCK/current"
  printf 'T=%s\n%s\n' "$(get HotelGuest connection.uuid)" "$1" > "$MOCK/state/run-$R.info"
  echo online > "$MOCK/state/run-$R.state"
}
setup
"$WJ" HotelGuest --confirm-within 5 >/dev/null 2>&1; R=$(lastrun)
# exec: $! is the worker itself, so kill -9 stops it (its trap can't run)
( HA_RUN=$R HA_DETACHED=1 exec "$WJ" HotelGuest >/dev/null 2>&1 ) & pid=$!
for _ in $(seq 50); do [ "$("$WJ" --result "$R")" = online ] && break; /usr/bin/sleep 0.1; done
kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null; rm -f "$MOCK/units/wifi-join"   # the worker dies
check "dead worker, unconfirmed: still on the target before the guard runs" [ "$(cur)" = HotelGuest ]
check "  ...although the target has internet" [ ! -s "$MOCK/offline" ]
"$WJ" --guard >/dev/null 2>&1
check "  ...the guard takes it back to the fallback" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and records a terminal result" grep -q "^ended: the join worker stopped before the run was settled; back on the fallback (guard)" "$MOCK/state/run-$R.state"
check "  ...--confirm is refused afterwards" [ "$("$WJ" --confirm "$R" >/dev/null 2>&1; echo $?)" = 3 ]

setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "hung worker past its confirmation deadline: the guard returns it" [ "$(cur)" = "Phone Hotspot" ]
check "  ...stops the worker" [ ! -e "$MOCK/units/wifi-join" ]
check "  ...records why" grep -q "not confirmed by its deadline" "$MOCK/state/run-$R.state"
check "  ...and marks the run expired" [ "$(readlink "$MOCK/state/decision-$R")" = expired ]
setup; online_run "TEST=5
RETURN_BY=1000" --test 5; touch "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "hung worker past its test time: the guard returns it" [ "$(cur)" = "Phone Hotspot" ]
check "  ...records why" grep -q "test time over" "$MOCK/state/run-$R.state"
setup; online_run "CONFIRM=5
CONFIRM_BY=$(( $(date +%s) + 300 ))" --confirm-within 5; touch "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "before the deadline the guard leaves a pending run alone" [ "$(cur)" = HotelGuest ]
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; ln -s kept "$MOCK/state/decision-$R"; touch "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "a confirmed run is not returned at the deadline" [ "$(cur)" = HotelGuest ]
setup; online_run "" ; rm -f "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "dead worker, settled run with internet: it stays" [ "$(cur)" = HotelGuest ]
check "  ...with a terminal result" grep -q "^ended: the join worker stopped without recording a result" "$MOCK/state/run-$R.state"

echo "== --confirm accepts only the live, pending run on its network"
setup; online_run "CONFIRM=5
CONFIRM_BY=$(( $(date +%s) + 300 ))" --confirm-within 5
echo "Phone Hotspot" > "$MOCK/current"; rm -f "$MOCK/units/wifi-join"
out=$("$WJ" --confirm "$R" 2>&1); rc=$?
check "stale run (worker gone, back on the hotspot): refused, exit 3" [ $rc = 3 ]
check "  ...says why" grep -q "worker of $R is not running" <<<"$out"
check "  ...and decides nothing" [ ! -e "$MOCK/state/decision-$R" ]
touch "$MOCK/units/wifi-join"
out=$("$WJ" --confirm "$R" 2>&1); rc=$?
check "live worker but the Wi-Fi is on the hotspot: refused" grep -q "not on the network of $R" <<<"$out"
echo HotelGuest > "$MOCK/current"
printf 'T=%s\nCONFIRM=5\nCONFIRM_BY=1000\n' "$(get HotelGuest connection.uuid)" > "$MOCK/state/run-$R.info"
out=$("$WJ" --confirm "$R" 2>&1)
check "past the deadline: refused" grep -q "deadline of $R has passed" <<<"$out"
printf 'T=%s\nCONFIRM=5\nCONFIRM_BY=%s\n' "$(get HotelGuest connection.uuid)" "$(( $(date +%s) + 300 ))" > "$MOCK/state/run-$R.info"
echo other-run > "$MOCK/state/active"
out=$("$WJ" --confirm "$R" 2>&1)
check "not the current run: refused" grep -q "is not the current run" <<<"$out"
echo "$R" > "$MOCK/state/active"
out=$("$WJ" --confirm "$R" 2>&1); rc=$?
check "current, live, pending, on its network, in time: confirmed" [ "$rc:$out" = "0:confirmed: $R" ]
check "  ...recorded as kept" [ "$(readlink "$MOCK/state/decision-$R")" = kept ]
rm "$MOCK/state/decision-$R"; ln -s expired "$MOCK/state/decision-$R"
out=$("$WJ" --confirm "$R" 2>&1); rc=$?
check "an expired run can't be confirmed" [ $rc = 3 ]

echo "== durations"
setup
"$WJ" HotelGuest --test 08 --confirm-within 010 >/dev/null 2>&1; rc=$?
check "--test 08 is 8 minutes (decimal, not octal)" [ $rc = 0 ]
check "  ...stored as 8 and 10" has "$MOCK/state/request-$(lastrun)" " 8 10 "
for bad in "--test 0" "--test 1441" "--test 1.5" "--confirm-within 121" "--confirm-within 0"; do
  setup
  # shellcheck disable=SC2086  # option and value on purpose
  out=$("$WJ" HotelGuest $bad 2>&1); rc=$?
  check "refuses $bad before changing anything (exit 2)" [ "$rc:$([ -e "$MOCK/profiles/HotelGuest.json" ] && echo changed)" = "2:" ]
done

echo "== saved fallback password and policy failures"
setup; modprof "Phone Hotspot" 802-11-wireless-security.psk ""
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "join refuses a fallback with psk-flags 0 but no saved password" grep -q "no saved password" <<<"$out"
check "  ...exit 1" [ $rc = 1 ]
check "  ...and the password is never printed" lacks /dev/stdin "fixture-secret" <<<"$("$WJ" --check 2>&1; setup; "$WJ" --check 2>&1)"
out=$(MOCK_UID=1000 "$WJ" --check 2>&1)
check "without sudo, --check says the saved password was not checked" grep -q "checked only with sudo" <<<"$out"
setup; touch "$MOCK/fail_list"
out=$("$WJ" HotelGuest 2>&1); rc=$?
check "the profile listing fails -> join refuses" grep -q "could not list the NetworkManager profiles" <<<"$out"
check "  ...exit 1, nothing started, Home untouched" [ "$rc:$([ -e "$MOCK/systemd-run.log" ] && echo started):$(get Home connection.autoconnect)" = "1::yes" ]
setup; echo Cafe > "$MOCK/current"; profile Cafe Cafe no -100 -1; echo Home > "$MOCK/fail_modify"
"$WJ" --fallback >/dev/null 2>&1; rc=$?
check "--fallback: back on the hotspot but policy failed -> exit 5" [ "$rc:$(cur)" = "5:Phone Hotspot" ]
setup
out=$("$WJ" --enforce --dry-run 2>&1); rc=$?
check "--enforce --dry-run lists the changes" grep -q "^disable	uuid-HomeNet	Home$" <<<"$out"
check "  ...and the fallback's" grep -q "^fallback	uuid-PhoneAP	Phone Hotspot$" <<<"$out"
check "  ...without changing anything" [ "$rc:$(get Home connection.autoconnect)" = "0:yes" ]

echo "== setup deadline (a worker stalled before it reports online)"
joining_run() {  # a run whose worker switched to HotelGuest and stalled; $1 = SETUP_BY
  "$WJ" HotelGuest "${@:2}" >/dev/null 2>&1
  R=$(lastrun); echo HotelGuest > "$MOCK/current"; rm -f "$MOCK/state/request-$R"
  printf 'SETUP_BY=%s\n' "$1" >> "$MOCK/state/run-$R.info"
}
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun)
check "the setup deadline is recorded before the worker starts" grep -q "^SETUP_BY=[0-9]" "$MOCK/state/run-$R.info"
check "  ...about 10 minutes ahead" [ $(( $(sed -n 's/^SETUP_BY=//p' "$MOCK/state/run-$R.info") - $(date +%s) )) -ge 590 ]
setup; joining_run 1000
"$WJ" --guard >/dev/null 2>&1
check "stalled while joining, target has internet: one guard check returns it" [ "$(cur)" = "Phone Hotspot" ]
check "  ...stops the worker" [ ! -e "$MOCK/units/wifi-join" ]
check "  ...records why" grep -q "^ended: not online within 10 min of starting (join or portal stalled); back on the fallback (guard)" "$MOCK/state/run-$R.state"
# the review's interrupted transitions: the worker stopped after recording its
# deadlines but before publishing "online"; a guard check stopped halfway
setup; joining_run 1000; printf 'CONFIRM_BY=%s\nRETURN_BY=\n' "$(( $(date +%s) + 600 ))" >> "$MOCK/state/run-$R.info"
"$WJ" --guard >/dev/null 2>&1
check "stalled between recording deadlines and publishing online: still returned" [ "$(cur)" = "Phone Hotspot" ]
setup; joining_run 1000; rm -f "$MOCK/units/wifi-join"          # a guard check stopped the worker, then died
"$WJ" --guard >/dev/null 2>&1
check "a guard check interrupted halfway is finished by the next one" [ "$(cur):$(grep -c "^ended: .*(guard)$" "$MOCK/state/run-$R.state")" = "Phone Hotspot:1" ]
setup; joining_run $(( $(date +%s) + 300 ))
"$WJ" --guard >/dev/null 2>&1
check "before the setup deadline the guard leaves a joining run alone" [ "$(cur)" = HotelGuest ]
check "  ...still joining" [ "$("$WJ" --result "$R")" = joining ]
rm -f "$MOCK/units/wifi-join"
"$WJ" --guard >/dev/null 2>&1
check "worker dead while joining, target has internet: returned" [ "$(cur)" = "Phone Hotspot" ]
check "  ...with a result" grep -q "^ended: the join worker stopped before getting online" "$MOCK/state/run-$R.state"
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun); sed -i 's/^SETUP_BY=.*/SETUP_BY=1001000/' "$MOCK/state/run-$R.info"
echo 0 > "$MOCK/portal_rc"; echo HotelGuest > "$MOCK/offline"
# fake clock: +%s jumps 10 min per call, so the deadline passes during the setup
mkdir -p "$MOCK/bin"
# shellcheck disable=SC2016  # the fake script's own expansions
printf '%s\n' '#!/bin/bash' \
  '[ "$1" = +%s ] && { n=$(cat "$MOCK/clock" 2>/dev/null || echo 1000000); echo $((n + 600)) > "$MOCK/clock"; echo $((n + 600)); exit; }' \
  'exec /usr/bin/date "$@"' > "$MOCK/bin/date"
chmod 755 "$MOCK/bin/date"
PATH=$MOCK/bin:$PATH detached HotelGuest
check "a worker whose setup deadline passes during the setup never publishes online" grep -q "^ended: not online within 10 min of starting; back on the fallback" "$MOCK/state/run-$R.state"
check "  ...and goes back" [ "$(cur)" = "Phone Hotspot" ]
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun); sed -i 's/^SETUP_BY=.*/SETUP_BY=1000/' "$MOCK/state/run-$R.info"
detached HotelGuest
check "a worker that starts after its setup deadline switches nothing" [ "$(cur):$(grep -c "con up uuid uuid-HotelGuest" "$MOCK/nmcli.log")" = "Phone Hotspot:0" ]
setup; echo 0 > "$MOCK/portal_rc"; "$WJ" HotelGuest --test 1 >/dev/null 2>&1; detached HotelGuest
check "the management address is logged after publishing online (diagnostic only)" grep -q "ONLINE on 'HotelGuest'.*" <<<"$(lastlog)"
check "  ...with the tailscale address" grep -q "tailscale: 100.64.0.1" <<<"$(lastlog)"

echo "== a return that can't free the radio is retried"
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"
"$WJ" --guard >/dev/null 2>&1
check "hotspot gone and the target won't go down: still on the target" [ "$(cur)" = HotelGuest ]
check "  ...the run is 'returning', not ended" grep -q "^returning: not confirmed by its deadline; 'HotelGuest' still holds wlan0" "$MOCK/state/run-$R.state"
check "  ...--result says in progress (exit 4)" [ "$("$WJ" --result "$R" >/dev/null; echo $?)" = 4 ]
check "  ...it tried to free the radio on every attempt" [ "$(grep -c "con down uuid $(get HotelGuest connection.uuid)" "$MOCK/nmcli.log")" = 4 ]
printf 'PhoneAP\n' >> "$MOCK/scan"; echo 0 > "$MOCK/fail_down"
"$WJ" --guard >/dev/null 2>&1
check "the hotspot is back: the next guard check finishes the return" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and ends the run" grep -q "^ended: not confirmed by its deadline; back on the fallback (guard)" "$MOCK/state/run-$R.state"
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun)
no_hotspot; echo 1 > "$MOCK/portal_rc"; echo 9 > "$MOCK/fail_down"; echo HotelGuest > "$MOCK/offline"
detached HotelGuest
check "the worker's own return can stay pending too" grep -q "^returning: portal login failed" "$MOCK/state/run-$R.state"
rm -f "$MOCK/units/wifi-join"; echo 0 > "$MOCK/fail_down"      # the worker has exited
"$WJ" --guard >/dev/null 2>&1
check "  ...the guard frees the radio when it can (hotspot still away)" [ -z "$(cur)" ]
check "  ...and ends the run honestly" grep -q "^ended: portal login failed.*; fallback not reachable yet, NetworkManager connects it when it appears (guard)" "$MOCK/state/run-$R.state"
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"; "$WJ" --guard >/dev/null 2>&1
printf 'PhoneAP\n' >> "$MOCK/scan"
"$WJ" --fallback >/dev/null 2>&1
check "wifi-join --fallback also finishes a pending return" grep -q "^ended: not confirmed by its deadline; back on the fallback (wifi-join --fallback)" "$MOCK/state/run-$R.state"
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"; "$WJ" --guard >/dev/null 2>&1; old=$R
printf 'PhoneAP\n' >> "$MOCK/scan"; echo 0 > "$MOCK/fail_down"; rm -f "$MOCK/units/wifi-join"
"$WJ" Cafe --test 1 >/dev/null 2>&1
check "a new join leaves a pending return pending until its worker takes it over" grep -q "^returning:" "$MOCK/state/run-$old.state"
detached Cafe
check "  ...the new worker takes it over before switching" grep -q "^ended: not confirmed by its deadline; superseded by run $(lastrun), which returns" "$MOCK/state/run-$old.state"
check "  ...and its own exit returns to the fallback" [ "$(cur)" = "Phone Hotspot" ]

# the review's case: the replacement fails to start while a return is pending
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"; "$WJ" --guard >/dev/null 2>&1; old=$R
rm -f "$MOCK/units/wifi-join"; echo wifi-join > "$MOCK/fail_run"; echo 0 > "$MOCK/fail_down"
out=$("$WJ" Cafe 2>&1); rc=$?
new=$(lastrun)
check "replacement can't start: exit 1" [ $rc = 1 ]
check "  ...the new run has a result for the laptop" grep -q "^ended: failed: the join worker could not be started" "$MOCK/state/run-$new.state"
check "  ...the old return is still pending" grep -q "^returning:" "$MOCK/state/run-$old.state"
check "  ...and still the current run" [ "$(cat "$MOCK/state/active")" = "$old" ]
printf 'PhoneAP\n' >> "$MOCK/scan"
"$WJ" --guard >/dev/null 2>&1
check "  ...the next guard check finishes it, although the target has internet" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and ends it" grep -q "^ended: not confirmed by its deadline; back on the fallback (guard)" "$MOCK/state/run-$old.state"

# review 05: an unanswered password prompt (--psk -) must not block the guard
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"; "$WJ" --guard >/dev/null 2>&1; old=$R
printf 'PhoneAP\n' >> "$MOCK/scan"; echo 0 > "$MOCK/fail_down"; rm -f "$MOCK/units/wifi-join"
modprof Home connection.autoconnect yes          # so that a policy change would show
mkfifo "$MOCK/tty-in"; exec 7<>"$MOCK/tty-in"
SHELL=/bin/bash script -qec "$WJ Cafe --psk -" /dev/null <"$MOCK/tty-in" >"$MOCK/tty-out" 2>&1 &
pid=$!
for _ in $(seq 100); do grep -q "Wi-Fi password for 'Cafe'" "$MOCK/tty-out" 2>/dev/null && break; /usr/bin/sleep 0.1; done
check "--psk -: the prompt waits for the password" grep -q "Wi-Fi password for 'Cafe'" "$MOCK/tty-out"
check "  ...without holding the lock" flock -n "$MOCK/state/lock" true
check "  ...and without touching the autoconnect policy yet" [ "$(get Home connection.autoconnect)" = yes ]
"$WJ" --guard >/dev/null 2>&1
check "  ...a guard check meanwhile finishes the pending return" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and ends it" grep -q "^ended: not confirmed by its deadline; back on the fallback (guard)" "$MOCK/state/run-$old.state"
echo 'typed pass' >&7; wait $pid; rc=$?; exec 7>&-
check "  ...once typed, the join goes ahead (exit 0)" [ $rc = 0 ]
check "  ...with the typed password saved" [ "$(get Cafe 802-11-wireless-security.psk)" = "typed pass" ]
check "  ...and the password is not echoed" lacks "$MOCK/tty-out" "typed pass"

echo "== an unreadable Wi-Fi state never ends a return"
# the review's case: the active-profile query fails while the target holds the radio
setup; online_run "CONFIRM=5
CONFIRM_BY=1000" --confirm-within 5; touch "$MOCK/units/wifi-join"
no_hotspot; echo 9 > "$MOCK/fail_down"; echo 99 > "$MOCK/fail_devshow"
"$WJ" --guard >/dev/null 2>&1
check "query fails: the run stays returning" grep -q "^returning: not confirmed by its deadline; the Wi-Fi state could not be read" "$MOCK/state/run-$R.state"
check "  ...and the target still holds the radio" [ "$(cur)" = HotelGuest ]
echo 0 > "$MOCK/fail_devshow"; echo 0 > "$MOCK/fail_down"; printf 'PhoneAP\n' >> "$MOCK/scan"
"$WJ" --guard >/dev/null 2>&1
check "query and hotspot back: the next check returns it" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and ends it" grep -q "^ended: not confirmed by its deadline; back on the fallback (guard)" "$MOCK/state/run-$R.state"
setup
echo 0 > "$MOCK/portal_rc"; "$WJ" HotelGuest --test 1 >/dev/null 2>&1
check "the guard timer is started quietly (no systemd-run chatter)" has "$MOCK/systemd-run.log" "--quiet"

echo "== the worker checks the fallback again just before leaving"
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun)
modprof "Phone Hotspot" 802-11-wireless-security.psk ""     # changed after queuing
detached HotelGuest
check "saved password removed after queuing: the worker refuses" grep -q "^ended: refused: the fallback failed its checks" "$MOCK/state/run-$R.state"
check "  ...switches nothing" [ "$(cur):$(grep -c "con up uuid uuid-HotelGuest" "$MOCK/nmcli.log")" = "Phone Hotspot:0" ]
check "  ...and logs which check failed" grep -q "fallback check failed: the fallback has no saved password" <<<"$(lastlog)"
setup
"$WJ" HotelGuest >/dev/null 2>&1; R=$(lastrun)
modprof "Phone Hotspot" connection.permissions user:alice
detached HotelGuest
check "restricted to a user after queuing: refused too" [ "$(cur):$(grep -c "con up uuid uuid-HotelGuest" "$MOCK/nmcli.log")" = "Phone Hotspot:0" ]

echo "== consistent status"
setup; online_run "CONFIRM=5
CONFIRM_BY=$(( $(date +%s) + 300 ))" --confirm-within 5; touch "$MOCK/units/wifi-join"
"$WJ" --confirm "$R" >/dev/null 2>&1
echo "Phone Hotspot" > "$MOCK/current"
out=$("$WJ" --confirm "$R" 2>&1); rc=$?
check "a repeated --confirm checks the network too: refused on the hotspot" [ "$rc" = 3 ]
check "  ...says why" grep -q "not on the network of $R" <<<"$out"
echo HotelGuest > "$MOCK/current"
check "  ...and on the target, a repeated --confirm is fine" [ "$("$WJ" --confirm "$R" 2>&1)" = "already confirmed: $R" ]
setup
( umask 077; "$WJ" HotelGuest >/dev/null 2>&1 )
check "the public state is readable by everyone even with umask 077" [ "$(/usr/bin/stat -c %a "$MOCK/state/run-$(lastrun).state")" = 644 ]
check "  ...the run record is root-only" [ "$(/usr/bin/stat -c %a "$MOCK/state/run-$(lastrun).info")" = 600 ]
setup
for bad in "--test 18446744073709551617" "--confirm-within 99999999999999999999"; do
  # shellcheck disable=SC2086  # option and value on purpose
  out=$("$WJ" HotelGuest $bad 2>&1); rc=$?
  check "refuses a huge $bad (no integer wrap-around)" [ "$rc:$([ -e "$MOCK/profiles/HotelGuest.json" ] && echo changed)" = "2:" ]
done
"$WJ" HotelGuest --test 0000000005 >/dev/null 2>&1
check "leading zeros alone don't make a value too long" has "$MOCK/state/request-$(lastrun)" " 5 "
setup
LC_ALL=de_DE.UTF-8 LANGUAGE=de "$WJ" --check >/dev/null 2>&1
check "nmcli runs untranslated (LC_ALL=C.UTF-8) whatever the user's locale" [ "$(sort -u "$MOCK/nmcli.locale")" = C.UTF-8 ]
"$WJ" HotelGuest >/dev/null 2>&1
check "the guard timer fires on time (AccuracySec)" has "$MOCK/systemd-run.log" "AccuracySec=5s"

echo "== recovery when the fallback is gone"
setup
"$WJ" HotelGuest >/dev/null 2>&1
no_hotspot; echo HotelGuest > "$MOCK/offline"; echo 1 > "$MOCK/portal_rc"
detached HotelGuest
check "hotspot gone: the failed network is taken down" has "$MOCK/nmcli.log" "con down uuid $(get HotelGuest connection.uuid)"
check "  ...so NetworkManager can autoconnect the fallback later" [ -z "$(cur)" ]
check "  ...a bounded number of tries (4)" [ "$(grep -c "con up uuid uuid-PhoneAP" "$MOCK/nmcli.log")" = 4 ]
check "  ...and the result says so" grep -q "fallback not reachable yet" <<<"$("$WJ" --result "$(lastrun)")"

echo "== guard"
setup
echo HotelGuest > "$MOCK/current"; profile HotelGuest HotelGuest no -100 -1; echo HotelGuest > "$MOCK/offline"
"$WJ" --guard >/dev/null 2>&1
check "guard: first offline check only counts" [ "$(cur)" = HotelGuest ]
"$WJ" --guard >/dev/null 2>&1
check "guard: wifi-join gone -> back to the fallback after 2 checks" [ "$(cur)" = "Phone Hotspot" ]
setup
echo HotelGuest > "$MOCK/current"; profile HotelGuest HotelGuest no -100 -1; echo HotelGuest > "$MOCK/offline"
touch "$MOCK/units/wifi-join"
for _ in 1 2 3; do "$WJ" --guard >/dev/null 2>&1; done
check "guard: wifi-join running -> waits for 4 checks" [ "$(cur)" = HotelGuest ]
"$WJ" --guard >/dev/null 2>&1
check "guard: 4th offline check -> back to the fallback" [ "$(cur)" = "Phone Hotspot" ]
check "guard: stops wifi-join first" has "$MOCK/systemctl.log" "stop wifi-join"
setup
profile Home HomeNet yes 0 -1
"$WJ" --guard >/dev/null 2>&1
check "guard: re-applies the autoconnect policy" [ "$(get Home connection.autoconnect)" = no ]
setup
echo HotelGuest > "$MOCK/current"; profile HotelGuest HotelGuest no -100 -1; echo HotelGuest > "$MOCK/offline"
exec 8>"$MOCK/state/lock"; flock 8
for _ in 1 2 3; do "$WJ" --guard >/dev/null 2>&1; done
exec 8>&-
check "guard: skips its rounds while a wifi-join command holds the lock" [ "$(cur)" = HotelGuest ]

echo "== --fallback"
setup
echo Cafe > "$MOCK/current"; profile Cafe Cafe no -100 -1; touch "$MOCK/units/wifi-join"
"$WJ" --fallback >/dev/null 2>&1; rc=$?
check "--fallback switches back" [ "$(cur)" = "Phone Hotspot" ]
check "  ...and exits 0" [ $rc = 0 ]
check "--fallback stops a running join" [ ! -e "$MOCK/units/wifi-join" ]
check "--on-fallback agrees" "$WJ" --on-fallback
setup
echo Cafe > "$MOCK/current"; profile Cafe Cafe no -100 -1; no_hotspot
"$WJ" --fallback >/dev/null 2>&1; rc=$?
check "--fallback exits non-zero when the hotspot cannot be reached" [ $rc != 0 ]
check "--on-fallback agrees (exit non-zero)" [ "$("$WJ" --on-fallback; echo $?)" != 0 ]

echo
echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
