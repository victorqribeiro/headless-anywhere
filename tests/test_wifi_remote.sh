#!/bin/bash
# Tests for bin/wifi-remote with a fake ssh (tests/mock-remote). Nothing is
# contacted. Run: tests/test_wifi_remote.sh
set -u
T=$(cd "$(dirname "$0")" && pwd)
WR=$T/../bin/wifi-remote
PASS=0 FAIL=0
lacks() { ! grep -q -- "$2" "$1"; }
check() { local d=$1; shift; if "$@"; then PASS=$((PASS + 1)); echo "ok   $d"; else FAIL=$((FAIL + 1)); echo "FAIL $d"; fi; }
MOCK=$(mktemp -d); export MOCK PATH=$T/mock-remote:$PATH
trap 'rm -rf "$MOCK"' EXIT
# handler: a fake machine. Commands answer from files in $MOCK:
#   join.out/join.rc  what "sudo wifi-join SSID ..." prints and its exit status
#   results           one line per --result poll: "RC TEXT" (RC 255 = unreachable); the last repeats
#   onfb.rc           exit status of --on-fallback; confirm.rc of --confirm
handler() {
  cat > "$MOCK/handler" <<'EOF'
#!/bin/bash
case "$1" in
  *"sudo wifi-join --confirm"*) echo confirmed >> "$MOCK/confirmed"; exit "$(cat "$MOCK/confirm.rc" 2>/dev/null || echo 0)" ;;
  *"sudo wifi-join --fallback"*) exit "$(cat "$MOCK/fallback.rc" 2>/dev/null || echo 0)" ;;
  *"sudo wifi-join"*) cat "$MOCK/join.out" 2>/dev/null; exit "$(cat "$MOCK/join.rc" 2>/dev/null || echo 255)" ;;
  *"wifi-join --result"*)
    n=$(( $(cat "$MOCK/polls" 2>/dev/null || echo 0) + 1 )); echo $n > "$MOCK/polls"
    line=$(sed -n "${n}p" "$MOCK/results"); [ -n "$line" ] || line=$(tail -1 "$MOCK/results")
    [ "${line%% *}" = 255 ] && exit 255
    echo "${line#* }"; exit "${line%% *}" ;;
  *"wifi-join --on-fallback"*) exit "$(cat "$MOCK/onfb.rc" 2>/dev/null || echo 0)" ;;
  *) exit 0 ;;
esac
EOF
  chmod 755 "$MOCK/handler"
  rm -f "$MOCK/polls" "$MOCK/confirmed" "$MOCK/join.rc" "$MOCK/onfb.rc" "$MOCK/confirm.rc" "$MOCK/fallback.rc"
  : > "$MOCK/ssh.log"
}

echo "== configuration"
out=$(HA_REMOTE_CONF=$MOCK/none "$WR" status 2>&1); rc=$?
check "no host configured: clear message, exit 2" [ $rc = 2 ]
check "  ...naming the config file" grep -q "$MOCK/none" <<<"$out"

printf 'HOST="my-box"\nWAIT_MIN=0\ntouch %s/executed\n' "$MOCK" > "$MOCK/remote.conf"
export HA_REMOTE_CONF=$MOCK/remote.conf
"$WR" status >/dev/null 2>&1
check "host read from remote.conf (quotes removed)" grep -q "my-box wifi-join --status" "$MOCK/ssh.log"
check "remote.conf is not executed" [ ! -e "$MOCK/executed" ]

# the README's style, with inline comments (the review's copy-paste case)
printf '%s\n' 'HOST=my-box          # an alias from ~/.ssh/config' 'WAIT_MIN=0           # minutes' > "$MOCK/remote2.conf"
: > "$MOCK/ssh.log"
HA_REMOTE_CONF=$MOCK/remote2.conf "$WR" status >/dev/null 2>&1; rc=$?
check "inline comments are not part of the host" grep -q " my-box wifi-join --status$" "$MOCK/ssh.log"
check "  ...nor of WAIT_MIN (no error)" [ $rc = 0 ]
printf 'HOST=my-box\nWAIT_MIN=ten\n' > "$MOCK/remote3.conf"
out=$(HA_REMOTE_CONF=$MOCK/remote3.conf "$WR" status 2>&1); rc=$?
check "a non-numeric WAIT_MIN is an error, exit 2" [ $rc = 2 ]
check "  ...that says which setting" grep -q "WAIT_MIN in .* must be a whole number" <<<"$out"

printf 'HOST=my-box\nWAIT_MIN=08\nCONFIRM_MIN=09\n' > "$MOCK/remote5.conf"
: > "$MOCK/ssh.log"
out=$(HA_REMOTE_CONF=$MOCK/remote5.conf "$WR" join Cafe 2>&1)
check "leading zeros are decimal (CONFIRM_MIN=09 -> 9)" grep -q "sudo wifi-join .*--confirm-within 9" "$MOCK/ssh.log"
printf 'HOST=my-box\nCONFIRM_MIN=0\n' > "$MOCK/remote6.conf"
out=$(HA_REMOTE_CONF=$MOCK/remote6.conf "$WR" status 2>&1); rc=$?
check "an out-of-range CONFIRM_MIN is an error, exit 2" [ $rc = 2 ]

printf 'HOST=my-box\nWAIT_MIN=18446744073709551617\n' > "$MOCK/remote7.conf"
out=$(HA_REMOTE_CONF=$MOCK/remote7.conf "$WR" status 2>&1); rc=$?
check "a huge WAIT_MIN is refused, not wrapped around (exit 2)" [ $rc = 2 ]

echo "== join"
handler; echo "wifi-join: the fallback network is not safe to rely on, so nothing was changed:" > "$MOCK/join.out"; echo 1 > "$MOCK/join.rc"
out=$("$WR" join "Hotel Guest" --name "Ann O'Neil" 2>&1); rc=$?
check "wifi-join refused (exit 1): stops at once with its exit code" [ $rc = 1 ]
check "  ...without waiting for the machine" test -z "$(grep "waiting" <<<"$out")"
check "arguments are quoted for the remote shell" grep -qF "sudo wifi-join  Hotel\\ Guest --name Ann\\ O\\'Neil" "$MOCK/ssh.log"
check "join is provisional by default" grep -q "sudo wifi-join .*--confirm-within 10" "$MOCK/ssh.log"

handler; : > "$MOCK/join.out"
out=$("$WR" join Cafe 2>&1); rc=$?
check "session lost before a run started: says so, exit 3" [ $rc = 3 ]
check "  ...message" grep -q "lost it before the join started" <<<"$out"

handler; printf 'RUN 20261208-101500-Cafe\nstarted in the background\n' > "$MOCK/join.out"
printf '%s\n' "255 x" "255 x" "4 joining" "0 online" > "$MOCK/results"
printf 'HOST=my-box\nWAIT_MIN=1\n' > "$MOCK/remote4.conf"
out=$(HA_REMOTE_CONF=$MOCK/remote4.conf "$WR" join Cafe 2>&1); rc=$?
check "join: waits through the drop, then confirms over SSH, exit 0" [ $rc = 0 ]
check "  ...polls the run it started" grep -q "wifi-join --result 20261208-101500-Cafe" "$MOCK/ssh.log"
check "  ...with authenticated batch-mode ssh" grep -q "BatchMode=yes.* my-box wifi-join --result" "$MOCK/ssh.log"
check "  ...and confirms that run" grep -q "sudo wifi-join --confirm 20261208-101500-Cafe" "$MOCK/ssh.log"
check "  ...reports it" grep -q "joined and confirmed over SSH" <<<"$out"

handler; printf 'RUN 20261208-101500-Cafe\n' > "$MOCK/join.out"
printf '%s\n' "4 joining" "3 ended: portal login failed (see /x); back on the fallback" > "$MOCK/results"
out=$(HA_REMOTE_CONF=$MOCK/remote4.conf "$WR" join Cafe 2>&1); rc=$?
check "join failed on the machine: exit 1" [ $rc = 1 ]
check "  ...shows wifi-join's result" grep -q "portal login failed" <<<"$out"
check "  ...and where the machine is" grep -q "back on its fallback network" <<<"$out"
check "  ...never confirms" [ ! -e "$MOCK/confirmed" ]

handler; printf 'RUN 20261208-101500-Cafe\n' > "$MOCK/join.out"
printf '%s\n' "255 x" > "$MOCK/results"
out=$("$WR" join Cafe 2>&1); rc=$?
check "machine never comes back: exit 3 (not verified)" [ $rc = 3 ]
check "  ...says it could not verify" grep -q "could not verify run 20261208-101500-Cafe within 0 min" <<<"$out"

handler; printf 'RUN 20261208-101500-Cafe\n' > "$MOCK/join.out"
printf '%s\n' "4 returning: not confirmed by its deadline; 'Cafe' still holds wlan0, the guard keeps trying (guard)" > "$MOCK/results"
out=$("$WR" join Cafe 2>&1); rc=$?
check "a return still pending is not success: exit 3" [ $rc = 3 ]
check "  ...says it is still going back" grep -q "still going back to the fallback" <<<"$out"
check "  ...never confirms" lacks "$MOCK/ssh.log" "sudo wifi-join --confirm"

handler; printf 'RUN 20261208-101500-Cafe\n' > "$MOCK/join.out"
printf '%s\n' "0 online" > "$MOCK/results"
out=$(HA_REMOTE_CONF=$MOCK/remote4.conf "$WR" join Cafe --no-confirm 2>&1); rc=$?
check "--no-confirm: not provisional" lacks "$MOCK/ssh.log" "--confirm-within"
check "  ...--no-confirm itself is not passed on" lacks "$MOCK/ssh.log" "--no-confirm"
check "  ...exit 0 when online" [ $rc = 0 ]

echo "== fallback"
handler; echo 1 > "$MOCK/fallback.rc"
"$WR" fallback >/dev/null 2>&1; rc=$?
check "fallback failed on the machine: exit code passed on" [ $rc = 1 ]
handler; echo 255 > "$MOCK/fallback.rc"
out=$(HA_REMOTE_CONF=$MOCK/remote4.conf "$WR" fallback 2>&1); rc=$?
check "fallback: session dropped -> checks --on-fallback, exit 0" [ $rc = 0 ]
check "  ...over SSH" grep -q "my-box wifi-join --on-fallback" "$MOCK/ssh.log"
handler; echo 5 > "$MOCK/fallback.rc"
out=$("$WR" fallback 2>&1); rc=$?
check "fallback: on it but the policy failed -> exit 5, said so" [ "$rc:$(grep -c "could not be restored" <<<"$out")" = "5:1" ]
handler; echo 255 > "$MOCK/fallback.rc"; echo 1 > "$MOCK/onfb.rc"
out=$("$WR" fallback 2>&1); rc=$?
check "fallback not verified: exit 3" [ $rc = 3 ]

echo
echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
