#!/bin/bash
# Open a lab tab in the running tmux session with the cluster nodes logged
# in over ssh and a live console pane running the given command (default:
# the serverspec checks). Re-running the tool refreshes the tab.
#
# Usage:
#   bash scripts/tmux-lab.sh ["console command"]
#   make tmux-lab CONSOLE_CMD='make check 2>&1'
#   make tmux-lab DISTRO=debian
#
# The console pane runs under the tmux server's environment, where DISTRO is
# unset, so the distro selection is propagated into the console command
# (see below). Explicit CONSOLE_CMD values are expected to also carry the
# distro selection when overriding (e.g. CONSOLE_CMD='make check DISTRO=debian 2>&1').
#
# Layout:
#   left (full height)  : rke2-server (master) over ssh
#   top-right           : rke2-agent (worker) over ssh
#   bottom-right        : console pane - streams the given command live
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/common.sh"

WIN_NAME="rke2-lab"
CONSOLE_CMD="${1:-${CONSOLE_CMD:-make check 2>&1}}"

# The console pane runs in the tmux server's environment, which does not
# carry the distro selection: without it being explicit in the command
# line, the embedded `make` falls back to the default (ubuntu) variant and
# the checks fail against the wrong guest user. Respect a DISTRO= already
# present in the command; otherwise append the resolved one.
case "$CONSOLE_CMD" in
  *DISTRO=*) ;;
  *) CONSOLE_CMD="${CONSOLE_CMD} DISTRO=${DISTRO}" ;;
esac

# Which session to target (the one we are attached to).
SESSION="${TMUX_SESSION:-$(tmux display-message -p '#{session_name}' 2>/dev/null || true)}"
if [ -z "$SESSION" ]; then
  echo "could not detect a tmux session; run this from inside a tmux session" >&2
  exit 1
fi

SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"
SSH_OPTS="-i $SSH_KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PreferredAuthentications=publickey,keyboard-interactive -o KbdInteractiveAuthentication=no"
SERVER_SSH="ssh $SSH_OPTS -p ${SERVER_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"
AGENT_SSH="ssh $SSH_OPTS -p ${AGENT_SSH_PORT} ${DEFAULT_USER}@127.0.0.1"

# Drop any stale tab from a previous run.
for wid in $(tmux list-windows -t "$SESSION" -F '#{window_index} #{window_name}' 2>/dev/null | awk -v n="$WIN_NAME" '$2 == n { print $1 }'); do
  tmux kill-window -t "${SESSION}:${wid}" 2>/dev/null || true
done

WINDOW=$(tmux new-window -n "$WIN_NAME" -t "$SESSION" -P -F '#{window_id}')

# Left: master ssh pane (full height, 55% width).
tmux select-window -t "$WINDOW"
tmux select-pane -t "${WINDOW}.1"
tmux split-window -h -t "${WINDOW}.1" -p 45 >/dev/null
# Split the right half: top = worker ssh, bottom = console (45% split).
RIGHT=$(tmux list-panes -t "$WINDOW" -F '#{pane_id}' | tail -1)
tmux split-window -v -t "$RIGHT" -p 40 >/dev/null

MASTER_PANE=$(tmux list-panes -t "$WINDOW" -F '#{pane_id}' | sed -n '1p')
WORKER_PANE=$(tmux list-panes -t "$WINDOW" -F '#{pane_id}' | sed -n '2p')
CONSOLE_PANE=$(tmux list-panes -t "$WINDOW" -F '#{pane_id}' | sed -n '3p')

# Stream the console command live.
tmux send-keys -t "$CONSOLE_PANE" "printf '\\033[1m=== rke2-lab console: %s ===\\033[0m\\n' '${CONSOLE_CMD}'; ${CONSOLE_CMD}" Enter

# Interactive ssh panes.
tmux send-keys -t "$MASTER_PANE" "printf '\\033[1m=== rke2-server (master) - ssh :${SERVER_SSH_PORT} ===\\033[0m\\n'; ${SERVER_SSH}" Enter
tmux send-keys -t "$WORKER_PANE" "printf '\\033[1m=== rke2-agent (worker) - ssh :${AGENT_SSH_PORT} ===\\033[0m\\n'; ${AGENT_SSH}" Enter

# Focus the tab and raise it.
tmux select-window -t "$WINDOW"

echo "opened tmux tab '${WIN_NAME}' in session '${SESSION}':"
echo "  left    : rke2-server (master) over ssh :${SERVER_SSH_PORT}"
echo "  top-right : rke2-agent (worker) over ssh :${AGENT_SSH_PORT}"
echo "  (the nexus VM is reachable on the shared segment; see README)"
echo "  console  : ${CONSOLE_CMD} (live serverspec output)"
