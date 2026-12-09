#!/bin/bash
# Install or update headless-anywhere on the headless machine (not on your laptop).
#
#   sudo ./install.sh --fallback "PROFILE" [--user NAME] [--iface IFACE]
#                     [--browser chrome|bundled|/path/to/browser] [--yes]
#
#   --fallback  NetworkManager profile of the network to always fall back to
#               (your phone hotspot). It must exist already: see README.
#               Required on the first install; later it changes the setting.
#   --user      unprivileged user that runs the portal browser (first install:
#               default $SUDO_USER; a dedicated user with no SSH keys is safer)
#   --iface     Wi-Fi interface, if NetworkManager manages more than one
#   --browser   chrome (default: Google Chrome must be installed), bundled
#               (Playwright downloads its own Chromium), or a browser's path
#   --yes       do not ask before changing autoconnect settings
#
# The settings in effect are /etc/headless-anywhere/config (or, on a first
# install, the example) with the options you give applied to it. Everything
# below uses those settings: the checks, the files, the health check and the
# autoconnect policy. Other settings in the config are kept.
#
# What it does, in this order:
#  1. checks prerequisites and the settings in effect;
#  2. stages the new version next to the installed one, without replacing
#     anything: portal script, wifi-join and a fresh Python venv with
#     Playwright (needs internet), and creates the portal user's portal.json
#     if missing;
#  3. runs the staged `wifi-join --check` with the new settings (it starts the
#     browser once). If that fails, it stops: the installed version, its
#     config and your networks are untouched;
#  4. shows the autoconnect changes (from the staged `wifi-join --enforce
#     --dry-run`) and asks whether to apply them;
#  5. under the lock the guard uses, refuses if a return to the fallback has
#     become pending meanwhile (the guard is left running to finish it);
#     otherwise, with the guard timer stopped (the next join starts it),
#     replaces the installed files and config, checking every step, then
#     applies the policy if you agreed and checks that it is in place (the
#     check must succeed and list no change left). A new --fallback whose policy you decline is not installed:
#     the config keeps the old one.
# It does not switch networks, enable services, or touch your SSH or firewall
# configuration. Re-running it is safe, and is also how you update.
set -u
export LC_ALL=C.UTF-8; unset LANGUAGE   # nmcli output is parsed: untranslated
SRC=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
ROOT=${HA_INSTALL_ROOT:-}               # tests only: install under this directory
LIB=$ROOT/usr/local/lib/headless-anywhere
ETC=$ROOT/etc/headless-anywhere
SBIN=$ROOT/usr/local/sbin
YES=0
G_FALLBACK="" G_USER="" G_IFACE="" G_BROWSER=""      # given on the command line
SET_FALLBACK=0 SET_USER=0 SET_IFACE=0 SET_BROWSER=0

die() { echo "install: $*" >&2; exit 1; }
usage() { sed -n 4,15p "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --fallback|--user|--iface|--browser) [ $# -ge 2 ] || usage ;;
  esac
  case "$1" in
    --fallback) G_FALLBACK=$2; SET_FALLBACK=1; shift 2 ;;
    --user) G_USER=$2; SET_USER=1; shift 2 ;;
    --iface) G_IFACE=$2; SET_IFACE=1; shift 2 ;;
    --browser) G_BROWSER=$2; SET_BROWSER=1; shift 2 ;;
    --yes) YES=1; shift ;;
    -h|--help) usage ;;
    *) echo "unknown option $1" >&2; usage ;;
  esac
done

[ "$(id -u)" = 0 ] || die "run with sudo"
if systemctl is-active -q wifi-join 2>/dev/null; then
  die "a join is running; update when it is not: sudo wifi-join --fallback, then run install.sh again"
fi

# ---- the settings in effect ----------------------------------------------------
TMPD=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$TMPD"' EXIT              # replaced once staging starts
if [ -e "$ETC/config" ]; then
  [ "$(stat -c %u "$ETC/config")" = 0 ] && [ $(( 8#$(stat -c %a "$ETC/config") & 8#022 )) = 0 ] \
    || die "$ETC/config must be owned by root and not writable by others (sudo chown root: $ETC/config && sudo chmod 644 $ETC/config)"
  base=$ETC/config FIRST=0
else
  [ $SET_FALLBACK = 1 ] || { echo "install: --fallback is required on the first install" >&2; usage; }
  [ $SET_USER = 1 ] || { G_USER=${SUDO_USER:-}; SET_USER=1; }
  base=$SRC/examples/config.example FIRST=1
  SET_IFACE=1 SET_BROWSER=1; G_BROWSER=${G_BROWSER:-chrome}
fi
# the base with the given settings replaced (or added), as shell-quoted values
Q_FALLBACK=$(printf '%q' "$G_FALLBACK") Q_USER=$(printf '%q' "$G_USER") \
Q_IFACE=$(printf '%q' "$G_IFACE") Q_BROWSER=$(printf '%q' "$G_BROWSER") \
S_FALLBACK=$SET_FALLBACK S_USER=$SET_USER S_IFACE=$SET_IFACE S_BROWSER=$SET_BROWSER \
awk 'BEGIN { split("FALLBACK PORTAL_USER WIFI_IFACE BROWSER", k, " "); split("FALLBACK USER IFACE BROWSER", e, " ")
             for (i in k) { key[k[i]] = e[i] } }
     { for (n in key) if ($0 ~ "^" n "=" && ENVIRON["S_" key[n]] == 1) { print n "=" ENVIRON["Q_" key[n]]; done[n] = 1; next } }
     { print }
     END { for (n in key) if (!(n in done) && ENVIRON["S_" key[n]] == 1) print n "=" ENVIRON["Q_" key[n]] }' \
  "$base" > "$TMPD/config" || die "could not prepare the config"
chmod 644 "$TMPD/config"
STATE=/run/headless-anywhere     # (set from the config just below)
# shellcheck disable=SC1091  # read the effective values (a root-owned file or ours)
eval "$( . "$TMPD/config"; printf 'FALLBACK=%q USER_NAME=%q IFACE=%q BROWSER=%q PROFILE=%q STATE=%q\n' \
          "${FALLBACK:-}" "${PORTAL_USER:-}" "${WIFI_IFACE:-}" "${BROWSER:-chrome}" "${PORTAL_PROFILE:-}" \
          "${STATE_DIR:-/run/headless-anywhere}")"
OLD_FALLBACK=""
# shellcheck disable=SC1091
[ $FIRST = 1 ] || OLD_FALLBACK=$( . "$ETC/config"; printf '%s' "${FALLBACK:-}")
echo "settings in effect: FALLBACK='$FALLBACK' PORTAL_USER='$USER_NAME' WIFI_IFACE='${IFACE:-auto}' BROWSER='$BROWSER'"
[ -n "$FALLBACK" ] || die "no fallback profile: give --fallback"
[ -n "$USER_NAME" ] && [ "$USER_NAME" != root ] || die "give --user: an unprivileged user that runs the portal browser (not root)"
USER_HOME=$(getent passwd "$USER_NAME" | cut -d: -f6)
[ -n "$USER_HOME" ] || die "user '$USER_NAME' does not exist"
# A return still pending is the guard's job, and the update stops the guard:
# refuse now, and again under the lock just before committing.
pending_return() { grep -ls '^returning:' "$STATE"/run-*.state 2>/dev/null | head -1; }
pending=$(pending_return)
[ -z "$pending" ] || die "a return to the fallback is still pending ($(cat "$pending")). Finish it first: sudo wifi-join --fallback"

# ---- prerequisites -----------------------------------------------------------
missing=()
for c in systemctl systemd-run nmcli curl runuser flock python3 getent stat timeout; do
  command -v $c >/dev/null || missing+=("$c")
done
[ ${#missing[@]} = 0 ] || die "missing commands: ${missing[*]}. On Debian/Ubuntu: apt install network-manager curl python3 python3-venv (systemd and util-linux provide the rest)."
[ -d /run/systemd/system ] || die "systemd is not the init system here; wifi-join needs systemd-run"
[ "$(nmcli -t -f RUNNING general 2>/dev/null)" = running ] || die "NetworkManager is not running. headless-anywhere only works with NetworkManager managing Wi-Fi (on Ubuntu Server/netplan: see README, Quick start)."
python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || die "Python 3.9 or newer is needed (found $(python3 --version 2>&1))"

managed=$(nmcli -t -f DEVICE,TYPE,STATE dev | awk -F: '$2 == "wifi" && $3 != "unmanaged" {print $1}')
if [ -n "$IFACE" ]; then
  printf '%s\n' "$managed" | grep -qxF -- "$IFACE" || die "'$IFACE' is not a Wi-Fi interface managed by NetworkManager (see: nmcli dev)"
else
  n=$(printf '%s\n' "$managed" | grep -c .)
  [ "$n" = 1 ] || die "found $n Wi-Fi interfaces managed by NetworkManager; pick one with --iface (see: nmcli dev)"
fi

nmcli -t -f NAME con show | grep -qxF -- "$FALLBACK" || die "no NetworkManager profile named '$FALLBACK'. Existing Wi-Fi profiles:
$(nmcli -t -f NAME,TYPE con show | awk -F: '$2 == "802-11-wireless" {print "    " $1}')
Create the hotspot profile first (README, 'Quick start', step 2)."

case $BROWSER in
  chrome) { command -v google-chrome >/dev/null || [ -x /opt/google/chrome/chrome ]; } \
            || die "Google Chrome is not installed. Install it (x86-64 only), or use --browser /usr/bin/chromium or --browser bundled." ;;
  bundled) ;;
  /*) [ -x "$BROWSER" ] || die "$BROWSER is not an executable" ;;
  *) die "BROWSER must be chrome, bundled or an absolute path, not '$BROWSER'" ;;
esac

if [ -e "$USER_HOME/.ssh" ] || id -nG "$USER_NAME" | grep -qwE 'sudo|wheel|admin'; then
  echo "note: the portal browser will run as '$USER_NAME', who has SSH keys or admin rights."
  echo "      A dedicated user is safer: sudo useradd --create-home --shell /usr/sbin/nologin ha-portal"
  echo "      then: sudo ./install.sh --user ha-portal  (see README, 'Security')"
fi

# ---- stage: the new version, next to the installed one -----------------------
STAGE=$LIB/.stage VID=venv-$(date +%Y%m%d%H%M%S)
VENV=$LIB/venvs/$VID
unstage() { rm -rf "$STAGE" "$VENV"; }
trap 'rm -rf "$TMPD"; [ "${COMMITTED:-0}" = 1 ] || unstage' EXIT
echo "staging the new version in $STAGE (the installed version is not touched yet)"
install -d -m 755 "$LIB" "$LIB/venvs" || die "cannot create $LIB"
rm -rf "$STAGE"; install -d -m 755 "$STAGE" || die "cannot create $STAGE"
{ install -m 644 "$SRC/lib/portal_login.py" "$STAGE/portal_login.py" \
  && install -m 644 "$SRC/requirements.txt" "$STAGE/requirements.txt" \
  && install -m 755 "$SRC/bin/wifi-join" "$STAGE/wifi-join"; } || die "cannot copy the files to $STAGE"
# A fresh venv in its own folder; "venv" becomes a link to it only when committing.
python3 -m venv "$VENV" || die "could not create a Python venv. On Debian/Ubuntu: apt install python3-venv"
echo "installing Playwright into $VENV (needs internet)"
export PLAYWRIGHT_BROWSERS_PATH=$LIB/browsers
[ "$BROWSER" = bundled ] || export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
"$VENV/bin/python" -m pip install -q --upgrade pip >/dev/null 2>&1
"$VENV/bin/python" -m pip install -q -r "$STAGE/requirements.txt" || die "pip install failed (offline? see the error above)"
if [ "$BROWSER" = bundled ]; then
  echo "downloading Playwright's Chromium into $LIB/browsers"
  "$VENV/bin/python" -m playwright install chromium || die "playwright install chromium failed"
fi
{ ln -s "$VENV" "$STAGE/venv" && ln -s "$LIB/browsers" "$STAGE/browsers"; } || die "cannot prepare $STAGE"
# the settings in effect, with the staged files
{ { cat "$TMPD/config"; echo "LIB_DIR=$(printf '%q' "$STAGE")"; } > "$TMPD/check.config" \
  && chmod 644 "$TMPD/check.config"; } || die "cannot prepare the check"
staged() { HA_CONFIG=$TMPD/check.config "$STAGE/wifi-join" "$@"; }

prof=${PROFILE:-$USER_HOME/.config/headless-anywhere/portal.json}
if [ ! -e "$prof" ]; then
  # shellcheck disable=SC2016  # $1/$2 expand in the inner sh
  runuser -u "$USER_NAME" -- sh -c 'umask 077; mkdir -p "$(dirname "$1")" && cp "$2" "$1"' sh "$prof" "$SRC/examples/portal.json.example" \
    && echo "created $prof: fill in your details (email, name...) for portals"
fi

# ---- health check of the staged version: the checks a join makes, plus a browser launch
echo
if ! staged --check; then
  echo
  echo "install: NOT READY (see the ERROR lines). Nothing was installed or changed:" >&2
  echo "the installed version (if any), its config and your networks are as they were." >&2
  echo "Fix the errors, then run install.sh again." >&2
  exit 1
fi

# ---- autoconnect policy: the preview comes from the staged wifi-join itself ---
changes=$(staged --enforce --dry-run) || die "could not read the NetworkManager profiles"
APPLY=0
echo
if [ -z "$changes" ]; then
  echo "Autoconnect policy: already in place ('$FALLBACK' is the only Wi-Fi profile that autoconnects)."
else
  echo "Autoconnect policy. It affects every Wi-Fi profile on this machine, now and"
  echo "on every wifi-join run (it does not disconnect anything):"
  printf '%s\n' "$changes" | grep -q '^fallback' \
    && echo "  - '$FALLBACK' will autoconnect, with priority 100 and unlimited retries"
  others=$(printf '%s\n' "$changes" | awk -F'\t' '$1 == "disable" {print $2 ":" $3}')
  if [ -n "$others" ]; then
    echo "  - these Wi-Fi profiles will stop autoconnecting (you can still join them with wifi-join):"
    printf '%s\n' "$others" | cut -d: -f2- | sed 's/^/      /'
  fi
  if [ $YES = 1 ]; then ans=y; else read -r -p "Apply it after installing? [y/N] " ans; fi
  case $ans in y|Y|yes) APPLY=1 ;; esac
fi

# ---- commit: replace the installed files, checking every step ----------------
incomplete() {
  echo "install: $*" >&2
  echo "install: the update is INCOMPLETE (some files may be new, some old). Your networks were not changed." >&2
  echo "Run install.sh again to finish it." >&2
  exit 1
}
# Under the lock that the guard and wifi-join commands use, so that no guard
# check runs while the files, the config and the policy change. The guard
# timer is only needed during a join, and none is running: stop it, so that a
# guard started by the old version can't apply a policy you have not accepted.
# The next join starts it again.
{ install -d -m 755 "$STATE" && exec 8>"$STATE/lock" && flock -w 300 8; } \
  || die "another wifi-join command is busy; nothing was installed. Try again in a moment"
systemctl is-active -q wifi-join 2>/dev/null && die "a join started meanwhile; nothing was installed"
# checked again under the lock: a return may have become pending while you
# answered the prompt, and the guard (left running) is what finishes it
pending=$(pending_return)
[ -z "$pending" ] || die "a return to the fallback became pending meanwhile ($(cat "$pending")). Nothing was installed and the guard keeps running. Finish it first (sudo wifi-join --fallback), then run install.sh again"
if systemctl is-active -q wifi-join-guard.timer 2>/dev/null; then
  systemctl stop wifi-join-guard.timer wifi-join-guard.service 2>/dev/null
  echo "stopped the guard timer (the next join starts it again)"
fi
# A new fallback takes effect only together with its policy: declined, the
# installed config (and its fallback) stays as it is.
KEEP_CONFIG=0
if [ $FIRST = 0 ] && [ $APPLY = 0 ] && [ -n "$changes" ] && [ "$FALLBACK" != "$OLD_FALLBACK" ]; then KEEP_CONFIG=1; fi

echo
echo "installing into $LIB, $SBIN and $ETC"
install -d -m 755 "$ETC" "$SBIN" || incomplete "cannot create $ETC or $SBIN"
COMMITTED=1     # from here on, the staged venv is kept (it becomes the venv)
# atomic renames: a wifi-join started meanwhile sees either the old or the new file
for f in portal_login.py requirements.txt; do
  { install -m 644 "$STAGE/$f" "$LIB/.$f.new" && mv -fT "$LIB/.$f.new" "$LIB/$f"; } || incomplete "cannot install $LIB/$f"
done
if [ -d "$LIB/venv" ] && [ ! -L "$LIB/venv" ]; then        # an older install's venv folder
  rm -rf "$LIB/venv.old"; mv "$LIB/venv" "$LIB/venv.old" || incomplete "cannot move the old venv aside"
fi
{ ln -sfn "venvs/$VID" "$LIB/.venv.new" && mv -fT "$LIB/.venv.new" "$LIB/venv"; } || incomplete "cannot switch to the new venv"
if [ $KEEP_CONFIG = 1 ]; then
  echo "keeping $ETC/config as it is (FALLBACK='$OLD_FALLBACK'): you declined the policy for '$FALLBACK'"
  cp "$ETC/config" "$TMPD/config"       # what stays installed is what is compared below
else
  if [ $FIRST = 1 ]; then echo "writing $ETC/config"
  elif cmp -s "$TMPD/config" "$ETC/config"; then echo "keeping $ETC/config (unchanged)"
  else echo "updating $ETC/config:"; diff "$ETC/config" "$TMPD/config" | sed -n 's/^[<>] /  &/p'; fi
  { cp "$TMPD/config" "$ETC/.config.new" && chown root: "$ETC/.config.new" \
    && chmod 644 "$ETC/.config.new" && mv -fT "$ETC/.config.new" "$ETC/config"; } || incomplete "cannot write $ETC/config"
fi
{ install -m 755 "$STAGE/wifi-join" "$SBIN/.wifi-join.new" && mv -fT "$SBIN/.wifi-join.new" "$SBIN/wifi-join"; } \
  || incomplete "cannot install $SBIN/wifi-join"
# what is installed is what was checked
for pair in "$STAGE/wifi-join:$SBIN/wifi-join" "$STAGE/portal_login.py:$LIB/portal_login.py" "$TMPD/config:$ETC/config"; do
  cmp -s "${pair%%:*}" "${pair#*:}" || incomplete "${pair#*:} is not the file that was checked"
done
[ "$(readlink -f "$LIB/venv")" = "$(readlink -f "$VENV")" ] || incomplete "$LIB/venv is not the venv that was checked"
rm -rf "$STAGE" "$LIB/venv.old"
for d in "$LIB"/venvs/venv-*; do [ "$d" = "$VENV" ] || rm -rf "$d"; done
wj() { HA_CONFIG=$ETC/config "$SBIN/wifi-join" "$@"; }

# ---- apply the policy, if agreed ----------------------------------------------
POLICY=ok
if [ -n "$changes" ]; then
  if [ $APPLY = 1 ]; then
    # remember what autoconnected before (first time only), so it can be restored
    if [ -n "$others" ] && [ ! -e "$ETC/autoconnect-before" ]; then
      { echo "# Wi-Fi profiles that autoconnected before headless-anywhere (UUID:NAME)"
        printf '%s\n' "$others"; } > "$ETC/autoconnect-before"
      echo "saved the previous autoconnect settings in $ETC/autoconnect-before (uninstall.sh shows how to restore them)"
    fi
    # in place = applied without errors, and a successful check lists no change left
    if ! wj --enforce; then POLICY=failed
    elif ! left=$(wj --enforce --dry-run); then POLICY=failed
    elif [ -n "$left" ]; then POLICY=failed; echo "install: still to change:" >&2; printf '%s\n' "$left" | sed 's/^/  /' >&2
    fi
  else POLICY=declined; fi
fi

echo
case $POLICY in
  ok)
    echo "Installed, the checks pass, and the autoconnect policy is in place. Before relying on it,"
    echo "with a recovery path still at hand, follow 'Quick start' in README.md from step 8: the"
    echo "portal dry run, a reboot test, and a test join with SSH on the target network." ;;
  declined)
    if [ $KEEP_CONFIG = 1 ]; then
      echo "Installed and the checks pass. The fallback is still '$OLD_FALLBACK': the change to '$FALLBACK'"
      echo "and its autoconnect policy were NOT APPLIED (you declined them). To switch, run install.sh"
      echo "again with --fallback and accept the policy."
    else
      echo "Installed and the checks pass, but the autoconnect policy is NOT APPLIED (you declined it)."
      echo "Until it is, NetworkManager may connect another network at boot instead of '$FALLBACK'."
      echo "Apply it with: sudo wifi-join --enforce   (then 'sudo wifi-join --enforce --dry-run' prints nothing)"
      echo "The first wifi-join run also applies it."
    fi ;;
  failed)
    echo "install: installed and the checks pass, but the autoconnect policy could NOT be applied or verified (see above)." >&2
    echo "Until it is, a reboot may not come back on '$FALLBACK'. See: sudo wifi-join --enforce --dry-run" >&2
    exit 1 ;;
esac
