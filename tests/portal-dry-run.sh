#!/bin/bash
# Run the real portal_login.py, with a real headless browser, against the fake
# portal in tests/fake_portal.py on 127.0.0.1. It does not touch Wi-Fi,
# NetworkManager or the internet check of the real network, so it is safe to
# run over SSH on the headless machine after install.sh.
#
#   tests/portal-dry-run.sh [--reject-no [--allow-marketing] | --sticky-opt-in | --choices] [--browser chrome|bundled|/path]
#
# Default: logs in, declines marketing and unticks the pre-ticked newsletter.
# --reject-no: the portal refuses "No"; the login must stop without agreeing.
# --reject-no --allow-marketing: it must answer "Yes" after two "No" answers.
# --sticky-opt-in: the newsletter box can't be unticked: it must stop, submitting nothing.
# --choices: two "which are you?" screens, then a form with a CPF and a styled terms box.
#
# Uses the venv installed by install.sh (override with PY=/path/to/python).
# Screenshots and logs go to tests/out/dry-run*/.
set -u
T=$(cd "$(dirname "$0")" && pwd)
PY=${PY:-/usr/local/lib/headless-anywhere/venv/bin/python}
BROWSER=chrome REJECT="" ALLOW="" STICKY="" CHOICES="" PROFILE=/nonexistent
[ -r /etc/headless-anywhere/config ] && BROWSER=$(sed -n 's/^BROWSER=//p' /etc/headless-anywhere/config | tr -d '"'"'" | tail -1)
while [ $# -gt 0 ]; do
  case "$1" in
    --reject-no) REJECT=--reject-no; shift ;;
    --allow-marketing) ALLOW=--allow-marketing; shift ;;
    --sticky-opt-in) STICKY=--sticky-opt-in; shift ;;
    --choices) CHOICES=--choices; shift ;;
    --browser) BROWSER=$2; shift 2 ;;
    *) sed -n 6,16p "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
  esac
done
[ -x "$PY" ] || { echo "no Python at $PY: run install.sh first, or set PY=" >&2; exit 1; }

OUT=$T/out/dry-run${REJECT:+-reject-no}${ALLOW:+-allow}${STICKY:+-sticky}${CHOICES:+-choices}
rm -rf "$OUT"; mkdir -p "$OUT"
if [ -n "$CHOICES" ]; then
  PROFILE=$OUT/profile.json
  echo '{"cpf": "000.000.001-91", "choices": ["I\u0027m Brazilian"]}' > "$PROFILE"
fi
python3 "$T/fake_portal.py" $REJECT $STICKY $CHOICES > "$OUT/server.out" 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null' EXIT
for _ in $(seq 50); do grep -q '^PORT ' "$OUT/server.out" && break; sleep 0.1; done
PORT=$(sed -n 's/^PORT //p' "$OUT/server.out")
[ -n "$PORT" ] || { echo "fake portal did not start:"; cat "$OUT/server.out"; exit 1; }
BASE=http://127.0.0.1:$PORT

echo "fake portal on $BASE; running portal_login.py with BROWSER=$BROWSER"
HA_CHECK_URL=$BASE/generate_204 HA_BROWSER=$BROWSER PLAYWRIGHT_BROWSERS_PATH=/usr/local/lib/headless-anywhere/browsers \
  "$PY" -B "$T/../lib/portal_login.py" --profile "$PROFILE" --out "$OUT" --url "$BASE/" \
  --email test@example.com --name "Test Guest" --room 101 $ALLOW
rc=$?
state=$(curl -s "$BASE/state")
echo "portal state: $state"
# the last submission: what the portal finally received
last=$(echo "$state" | python3 -c 'import json,sys; s=json.load(sys.stdin)["submissions"]; print(json.dumps(s[-1] if s else {}))')
fail() { echo "FAIL: $* (exit $rc). Screenshots and portal.log are in $OUT"; exit 1; }
if [ -n "$CHOICES" ]; then
  [ $rc = 0 ] || fail "portal_login.py failed"
  echo "$last" | grep -q '"picked": "I.m Brazilian,Guest"' || fail "wrong answers picked"
  echo "PASS: answered both screens, ticked the styled terms box, filled the form"
elif [ -n "$STICKY" ]; then
  [ $rc = 3 ] || fail "expected exit 3 (stopped)"
  echo "$state" | grep -q '"submissions": \[\]' || fail "submitted a form with the opt-in still ticked"
  echo "PASS: the opt-in could not be unticked, so it stopped without submitting (exit 3)"
elif [ -z "$REJECT" ]; then
  [ $rc = 0 ] || fail "portal_login.py failed"
  echo "$state" | grep -q '"logged_in": true' || fail "not logged in"
  echo "$last" | grep -q '"marketing": "0"' || fail "did not decline marketing"
  echo "$last" | grep -q '"newsletter"' && fail "left the pre-ticked newsletter box ticked"
  echo "PASS: logged in, declined marketing, unticked the newsletter"
elif [ -z "$ALLOW" ]; then
  [ $rc = 3 ] || fail "expected exit 3 (stopped)"
  echo "$state" | grep -q '"marketing": "1"' && fail "agreed to marketing without --allow-marketing"
  echo "PASS: No was refused, so it stopped without agreeing (exit 3)"
else
  [ $rc = 0 ] || fail "portal_login.py failed"
  echo "$state" | grep -q '"logged_in": true' || fail "not logged in"
  n=$(echo "$state" | grep -o '"marketing": "0"' | wc -l)
  [ "$n" -ge 2 ] || fail "answered Yes before No was refused twice"
  echo "PASS: No was refused twice, so it answered Yes (allowed, and logged a WARNING)"
fi
