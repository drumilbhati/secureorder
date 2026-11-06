#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GRPC_BASE_PORT="${GRPC_BASE_PORT:-12345}"
RAFT_BASE_PORT="${RAFT_BASE_PORT:-7000}"
STATE_DIR="${ROOT_DIR}/.local/raft-5"
if [[ "$GRPC_BASE_PORT" != 12345 || "$RAFT_BASE_PORT" != 7000 ]]; then
  STATE_DIR="${ROOT_DIR}/.local/raft-5-${GRPC_BASE_PORT}-${RAFT_BASE_PORT}"
fi
LOG_DIR="${STATE_DIR}/logs"

if [[ ! -d "$LOG_DIR" ]]; then
  echo "No log directory found at $LOG_DIR"
  exit 1
fi

for log_file in "${LOG_DIR}"/*.log; do
  node_id=$(basename "$log_file" .log)
  if grep -qi "entering leader state" "$log_file"; then
    # Get the latest leadership entry
    if [[ $(grep -i "entering leader state" "$log_file" | tail -1) ]]; then
        # Check if it didn't leave leader state since then
        last_leader_entry=$(grep -ni "entering leader state" "$log_file" | tail -1 | cut -d: -f1)
        last_follower_entry=$(grep -ni "entering follower state" "$log_file" | tail -1 | cut -d: -f1 || echo 0)
        last_candidate_entry=$(grep -ni "entering candidate state" "$log_file" | tail -1 | cut -d: -f1 || echo 0)

        if [[ $last_leader_entry -gt $last_follower_entry ]] && [[ $last_leader_entry -gt $last_candidate_entry ]]; then
            grpc_port=$(grep "gRPC bind" "$log_file" | head -1 | awk -F: '{print $NF}')
            echo "LEADER: ${node_id} (gRPC on port ${grpc_port})"
            exit 0
        fi
    fi
  fi
done

echo "Leader not found in logs. The cluster might still be electing or logs have rotated."
