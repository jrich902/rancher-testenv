#!/bin/bash
# Stop the lab cluster VMs gracefully (SIGTERM via pidfile, then SIGKILL fallback).
# Order: the cluster comes down first, then the Nexus VM that serves it.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

stop_vm() {
  local name="$1"
  local pidfile="$RUN_DIR/rke2-${name}.pid"
  if [ ! -f "$pidfile" ]; then
    echo "rke2-${name}: not running (no pidfile)"
    return 0
  fi
  local pid
  pid="$(cat "$pidfile")"
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "rke2-${name}: stale pidfile (pid $pid)"
    rm -f "$pidfile"
    return 0
  fi
  echo "stopping rke2-${name} (pid $pid) ..."
  kill -TERM "$pid" 2>/dev/null || true
  for i in $(seq 1 60); do
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "rke2-${name}: stopped"
      rm -f "$pidfile"
      return 0
    fi
    sleep 1
  done
  echo "rke2-${name}: timed out gracefully, sending SIGKILL"
  kill -KILL "$pid" 2>/dev/null || true
  rm -f "$pidfile"
}

stop_vm agent
stop_vm server
stop_vm nexus
