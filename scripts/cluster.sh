#!/usr/bin/env bash
#
# Start all three nodes at once, in the background, logging to tmp/log.
# Ctrl-C stops all of them.
#
# Running each node in its own terminal (./scripts/node.sh 1, 2, 3) gives nicer
# output and is the better choice while you are actually reading logs. This
# script is for when you just want the cluster up.
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p tmp/log

# Compile once up front. All three nodes share _build, and letting them race
# into a first compile produces confusing interleaved output.
echo "compiling..."
mix compile >/dev/null

pids=()

cleanup() {
  echo
  echo "stopping cluster..."
  for pid in "${pids[@]:-}"; do
    kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true
}
trap cleanup EXIT INT TERM

for n in 1 2 3; do
  ./scripts/node.sh "$n" >"tmp/log/node${n}.log" 2>&1 &
  pids+=("$!")
  echo "  node${n}@127.0.0.1  ->  http://localhost:$((4000 + n - 1))   (tmp/log/node${n}.log)"
done

cat <<'EOF'

Cluster starting. Give it a couple of seconds to connect, then try:

  1. Open http://localhost:4000 and sign in as alice
  2. Open http://localhost:4001 in another browser (or a private window) as bob
  3. Send messages - they cross nodes with no broker involved
  4. Open http://localhost:4002 as alice again to see multi-session presence

Ctrl-C to stop all three.
EOF

wait
