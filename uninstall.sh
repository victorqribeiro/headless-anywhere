#!/bin/bash
# Remove headless-anywhere from the headless machine.
#
#   sudo ./uninstall.sh [--purge]
#
# Removes /usr/local/sbin/wifi-join and /usr/local/lib/headless-anywhere and
# stops the guard timer. --purge also removes /etc/headless-anywhere, the run
# logs in /var/log/headless-anywhere, and the portal user's portal.json and
# screenshots of portals.
# NetworkManager profiles are left exactly as they are: your fallback keeps
# autoconnecting, and other Wi-Fi profiles keep autoconnect off. The commands
# to turn autoconnect back on where it was on before installing are printed.
# It refuses to run while a join is active, because stopping that switches
# the Wi-Fi back to the fallback (and may drop your SSH session).
set -u
export LC_ALL=C.UTF-8; unset LANGUAGE   # nmcli output is parsed: untranslated
PURGE=0
case "${1:-}" in
  "") ;;
  --purge) PURGE=1 ;;
  *) sed -n 4,14p "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
[ "$(id -u)" = 0 ] || { echo "uninstall: run with sudo" >&2; exit 1; }

if systemctl is-active -q wifi-join; then
  echo "uninstall: wifi-join is running (the machine is on a network it joined)." >&2
  echo "First go back to the fallback with: sudo wifi-join --fallback" >&2
  exit 1
fi

ETC=/etc/headless-anywhere
PORTAL_USER="" RUNS_DIR="" LOG_DIR="" STATE_DIR=""
if [ -r $ETC/config ] && [ "$(stat -c %u $ETC/config)" = 0 ]; then
  # shellcheck disable=SC1091
  . $ETC/config
fi
LOG_DIR=${LOG_DIR:-/var/log/headless-anywhere} STATE_DIR=${STATE_DIR:-/run/headless-anywhere}

# The restore commands, before --purge removes the list.
restore=""
if [ -r $ETC/autoconnect-before ]; then
  while IFS=: read -r uuid name; do
    case $uuid in ""|\#*) continue ;; esac
    [ "$(nmcli -g connection.autoconnect con show uuid "$uuid" 2>/dev/null)" = no ] || continue
    restore+="  sudo nmcli con modify uuid $uuid connection.autoconnect yes   # $name"$'\n'
  done < $ETC/autoconnect-before
fi

systemctl stop wifi-join-guard.timer wifi-join-guard.service 2>/dev/null
systemctl reset-failed wifi-join-guard.timer wifi-join-guard.service wifi-join.service 2>/dev/null
rm -f /usr/local/sbin/wifi-join /usr/local/sbin/.wifi-join.new
rm -rf /usr/local/lib/headless-anywhere "$STATE_DIR"
echo "removed wifi-join, its library and venv; stopped the guard timer"

if [ $PURGE = 1 ]; then
  rm -rf $ETC "$LOG_DIR"
  echo "removed $ETC and $LOG_DIR"
  if [ -n "$PORTAL_USER" ]; then
    home=$(getent passwd "$PORTAL_USER" | cut -d: -f6)
    if [ -n "$home" ]; then
      runs=${RUNS_DIR:-$home/.local/state/headless-anywhere/runs}
      # as that user: it owns these files, and root should not follow links in its home
      runuser -u "$PORTAL_USER" -- rm -rf "$home/.config/headless-anywhere" "$runs"
      runuser -u "$PORTAL_USER" -- rmdir "$home/.local/state/headless-anywhere" 2>/dev/null
      echo "removed $home/.config/headless-anywhere and $runs"
    fi
  fi
else
  echo "kept $ETC, $LOG_DIR and the portal user's profile and screenshots (use --purge to remove them)"
fi

echo
echo "NetworkManager profiles were not changed. Wi-Fi profiles now:"
nmcli -t -f NAME,TYPE,AUTOCONNECT,AUTOCONNECT-PRIORITY con show \
  | awk -F: '$2 == "802-11-wireless" {print "  " $1 " (autoconnect " $3 ", priority " $4 ")"}'
if [ -n "$restore" ]; then
  echo "These autoconnected before headless-anywhere was installed. To restore that:"
  printf '%s' "$restore"
fi
echo "Delete a network you no longer need with: sudo nmcli con delete \"NAME\""
