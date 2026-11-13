#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: [REQUESTS=10] [INTERVAL=1] [GRPC_BASE_PORT=12345] ./scripts/client-5-node-raft.sh [client flags]

Sends one encrypted request at a time to a randomly chosen node in the
five-node cluster. REQUESTS=0 (the default) runs until Ctrl+C. INTERVAL is
the delay in seconds between completed attempts. Other flags are passed
to bin/client, for example -side=SELL -amount=2 -timeout=10s.
The destination address is selected by this script for every request.
Stopping this client leaves the servers running.
USAGE
  exit 0
fi

GRPC_BASE_PORT="${GRPC_BASE_PORT:-12345}"
REQUESTS="${REQUESTS:-0}"
INTERVAL="${INTERVAL:-1}"
if ! [[ "$GRPC_BASE_PORT" =~ ^[0-9]+$ ]] ||
   (( GRPC_BASE_PORT < 1024 || GRPC_BASE_PORT > 65531 )); then
  echo "GRPC_BASE_PORT must be an integer between 1024 and 65531." >&2
  exit 1
fi
if ! [[ "$REQUESTS" =~ ^(0|[1-9][0-9]*)$ ]]; then
  echo "REQUESTS must be a nonnegative integer (0 runs continuously)." >&2
  exit 1
fi
if ! [[ "$INTERVAL" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  echo "INTERVAL must be a nonnegative number of seconds." >&2
  exit 1
fi

if [[ ! -x "${ROOT_DIR}/bin/client" ]]; then
  echo "bin/client not found. Run ./scripts/build-local.sh first." >&2
  exit 1
fi

export LD_LIBRARY_PATH="${ROOT_DIR}/cpp/build/lib:${LD_LIBRARY_PATH:-}"
trap 'echo; echo "Client stopped; servers remain running."; exit 130' INT TERM

echo "Sending requests to random nodes on ports ${GRPC_BASE_PORT}–$((GRPC_BASE_PORT + 4))."
echo "Press Ctrl+C to stop the client; servers remain running."
sent=0
failed=0
while (( REQUESTS == 0 || sent < REQUESTS )); do
  # Reject the last three values so all five nodes are equally likely.
  choice=$RANDOM
  while (( choice >= 32765 )); do choice=$RANDOM; done
  index=$((choice % 5))
  addr="localhost:$((GRPC_BASE_PORT + index))"
  sent=$((sent + 1))
  echo
  echo "Request ${sent} -> node-$((index + 1)) (${addr})"
  if ! "${ROOT_DIR}/bin/client" "$@" -addr="$addr"; then
    failed=$((failed + 1))
    echo "Request ${sent} failed; continuing with the next random node." >&2
  fi
  if (( REQUESTS == 0 || sent < REQUESTS )); then
    sleep "$INTERVAL"
  fi
done

echo "Finished: ${sent} requests, ${failed} failures. Servers remain running."
(( failed == 0 ))
