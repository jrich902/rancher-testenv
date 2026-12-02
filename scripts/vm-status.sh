#!/bin/bash
# Report on the state of the lab cluster VMs.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

print_vm() {
  local name="$1" port="$2"
  local pidfile="$RUN_DIR/rke2-${name}.pid"
  local status="down"
  if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    status="up (pid $(cat "$pidfile"))"
  fi
  local tcp_state="closed"
  if (exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null; then
    tcp_state="open"
  fi
  printf "rke2-%-7s %-28s ssh:127.0.0.1:%-5s %s\n" "$name" "$status" "$port" "$tcp_state"
}

print_vm nexus "$NEXUS_SSH_PORT"
print_vm server "$SERVER_SSH_PORT"
print_vm agent "$AGENT_SSH_PORT"
