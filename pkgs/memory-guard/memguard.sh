#!@bash@/bin/bash
# memguard: look at the memory guard, stop it and start it.
set -euo pipefail

service=org.nixos.memory-guard
plist=/Library/LaunchDaemons/$service.plist
log=/var/log/memory-guard.log

guard_pid() { /usr/bin/pgrep -x memory-guard || true; }
loaded() { /bin/launchctl print "system/$service" >/dev/null 2>&1; }

wait_for() { # wait_for running|stopped
  for _ in {1..50}; do
    if [[ $1 == running && -n $(guard_pid) ]]; then return 0; fi
    if [[ $1 == stopped && -z $(guard_pid) ]] && ! loaded; then return 0; fi
    /bin/sleep 0.2
  done
  echo "The memory guard is still not $1 after 10 seconds. See: memguard log" >&2
  return 1
}

start() {
  if loaded; then
    echo "The memory guard is already running."
    return
  fi
  /usr/bin/sudo /bin/launchctl bootstrap system "$plist"
  wait_for running
  echo "Memory guard started."
}

stop() {
  if ! loaded; then
    echo "The memory guard is already stopped."
    return
  fi
  /usr/bin/sudo /bin/launchctl bootout "system/$service"
  wait_for stopped
  echo "Memory guard stopped. Nothing protects this Mac until 'memguard start' or a reboot."
}

status() {
  local pid
  pid=$(guard_pid)
  if [[ -n $pid ]]; then
    echo "Memory guard: running (pid $pid)"
  else
    echo "Memory guard: STOPPED (start it with: memguard start)"
  fi
  echo
  @list@
  echo
  echo "Last actions:"
  /usr/bin/grep -E ' (Paused|Killing|Resumed|Took over) ' "$log" 2>/dev/null | /usr/bin/tail -n 5 || echo "  none yet"
}

usage() {
  cat <<'EOF'
Usage: memguard [COMMAND]

  status    is it running, how memory is, what it watches (default)
  start     start it
  stop      stop it until 'memguard start' or a reboot
  restart   stop it, then start it
  log       show the log and follow it (Ctrl-C to leave)
EOF
}

case ${1:-status} in
status) status ;;
start) start ;;
stop) stop ;;
restart)
  stop
  start
  ;;
log) exec /usr/bin/tail -n 30 -F "$log" ;;
-h | --help | help) usage ;;
*)
  usage >&2
  exit 64
  ;;
esac
