#!/usr/bin/env bash
#
# Start one node of the chat cluster in the foreground.
#
#   ./scripts/node.sh 1   -> node1@127.0.0.1  on  http://localhost:4000
#   ./scripts/node.sh 2   -> node2@127.0.0.1  on  http://localhost:4001
#   ./scripts/node.sh 3   -> node3@127.0.0.1  on  http://localhost:4002
#
# Two flags are what make clustering possible, and both matter:
#
#   --name    gives the VM a routable long name. Without it the node is
#             :nonode@nohost and cannot be connected to at all.
#   --cookie  is the shared secret for distributed Erlang. Every node must use
#             the same value or connection attempts are refused.
#
# The node names here must match the `hosts` list in config/runtime.exs.
set -euo pipefail

n="${1:-1}"

case "$n" in
  1 | 2 | 3) ;;
  *)
    echo "usage: $0 <1|2|3>" >&2
    exit 1
    ;;
esac

cd "$(dirname "$0")/.."

# runtime.exs reads PORT, so each node binds its own HTTP listener.
export PORT=$((4000 + n - 1))

echo "node${n}@127.0.0.1  ->  http://localhost:${PORT}"

exec elixir \
  --name "node${n}@127.0.0.1" \
  --cookie scalable_chat \
  -S mix phx.server
