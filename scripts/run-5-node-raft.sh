#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

GRPC_BASE_PORT="${GRPC_BASE_PORT:-12345}"
RAFT_BASE_PORT="${RAFT_BASE_PORT:-7100}"
BATCH_SIZE="${BATCH_SIZE:-1}"
if ! [[ "$GRPC_BASE_PORT" =~ ^[0-9]+$ && "$RAFT_BASE_PORT" =~ ^[0-9]+$ ]] ||
   (( GRPC_BASE_PORT < 1024 || GRPC_BASE_PORT > 65531 || RAFT_BASE_PORT < 1024 || RAFT_BASE_PORT > 65531 )); then
  echo "Both base ports must be integers between 1024 and 65531." >&2
  exit 1
fi
if ! [[ "$BATCH_SIZE" =~ ^[1-9][0-9]*$ ]]; then
  echo "BATCH_SIZE must be a positive integer." >&2
  exit 1
fi
STATE_DIR="${ROOT_DIR}/.local/raft-5"
if [[ "$GRPC_BASE_PORT" != 12345 || "$RAFT_BASE_PORT" != 7000 ]]; then
  STATE_DIR="${ROOT_DIR}/.local/raft-5-${GRPC_BASE_PORT}-${RAFT_BASE_PORT}"
fi
LOG_DIR="${STATE_DIR}/logs"
PID_DIR="${STATE_DIR}/pids"
DATA_DIR="${STATE_DIR}/data"

PEERS=""
GRPC_PEERS=""
for index in 0 1 2 3 4; do
  [[ -n "$PEERS" ]] && PEERS+=","
  [[ -n "$GRPC_PEERS" ]] && GRPC_PEERS+=","
  PEERS+="node-$((index + 1))=127.0.0.1:$((RAFT_BASE_PORT + index))"
  GRPC_PEERS+="node-$((index + 1))=127.0.0.1:$((GRPC_BASE_PORT + index))"
done

mkdir -p "$LOG_DIR" "$PID_DIR" "$DATA_DIR"

if [[ "${1:-}" == "--rebuild" ]]; then
  "${ROOT_DIR}/scripts/build-local.sh"
fi

if [[ "${1:-}" == "--fresh" ]] || [[ "${2:-}" == "--fresh" ]]; then
  # Stop existing processes first
  for pid_file in "${PID_DIR}"/*.pid; do
    if [[ -f "$pid_file" ]]; then
      pid=$(cat "$pid_file")
      kill "$pid" >/dev/null 2>&1 || true
      rm -f "$pid_file"
    fi
  done
  rm -rf "${DATA_DIR}"/*
fi

if [[ ! -x "${ROOT_DIR}/bin/sequencer" ]]; then
  echo "bin/sequencer not found. Building binaries first."
  "${ROOT_DIR}/scripts/build-local.sh"
fi

# Refuse to launch a partial cluster when another service owns a required port.
for index in 0 1 2 3 4; do
  node_id="node-$((index + 1))"
  pid_file="${PID_DIR}/${node_id}.pid"
  if [[ -f "$pid_file" ]] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then
    continue
  fi
  for port in "$((GRPC_BASE_PORT + index))" "$((RAFT_BASE_PORT + index))"; do
    if lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | grep -q .; then
      echo "Port $port is already in use; stop that process before starting the cluster." >&2
      exit 1
    fi
  done
done

start_node() {
  local node_id="$1"
  local grpc_addr="$2"
  local raft_bind="$3"
  local bootstrap="$4"
  local log_file="${LOG_DIR}/${node_id}.log"
  local pid_file="${PID_DIR}/${node_id}.pid"
  local node_data_dir="${DATA_DIR}/${node_id}"

  if [[ -f "$pid_file" ]]; then
    local existing_pid
    existing_pid="$(cat "$pid_file")"
    if kill -0 "$existing_pid" >/dev/null 2>&1; then
      echo "${node_id} is already running with pid ${existing_pid}"
      return
    fi
    rm -f "$pid_file"
  fi

  local args=(
    "${ROOT_DIR}/bin/sequencer"
    -ordering=raft
    "-grpc-addr=${grpc_addr}"
    "-raft-node-id=${node_id}"
    "-raft-bind=${raft_bind}"
    "-raft-peers=${PEERS}"
	"-raft-grpc-peers=${GRPC_PEERS}"
    "-raft-data-dir=${node_data_dir}"
    "-batch-size=${BATCH_SIZE}"
  )

  if [[ "$bootstrap" == "true" ]]; then
    args+=(-raft-bootstrap)
  fi

  # Make sure we export LD_LIBRARY_PATH for the sequencer
  export LD_LIBRARY_PATH="${ROOT_DIR}/cpp/build/lib:${LD_LIBRARY_PATH:-}"

  nohup "${args[@]}" < /dev/null >"$log_file" 2>&1 &
  local pid=$!
  echo "$pid" >"$pid_file"
  sleep 0.3
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "${node_id} exited during startup; see ${log_file}" >&2
    rm -f "$pid_file"
    exit 1
  fi
  echo "Started ${node_id} pid=${pid} grpc=${grpc_addr} raft=${raft_bind}"
}

echo "Starting 5-node sequencer cluster (batch size: ${BATCH_SIZE})..."
start_node node-1 ":${GRPC_BASE_PORT}" "127.0.0.1:${RAFT_BASE_PORT}" true
sleep 1
for index in 1 2 3 4; do
  start_node "node-$((index + 1))" ":$((GRPC_BASE_PORT + index))" "127.0.0.1:$((RAFT_BASE_PORT + index))" false
done

echo
echo "Cluster state:"
echo "  Logs: ${LOG_DIR}"
echo "  PIDs: ${PID_DIR}"
for index in 0 1 2 3 4; do
  echo "  Node $((index + 1)) gRPC: localhost:$((GRPC_BASE_PORT + index))"
done
echo
echo "Servers are running in the background and stay up until explicitly stopped."
echo
echo "Useful commands:"
echo "  tail -f ${LOG_DIR}/node-1.log"
echo "  GRPC_BASE_PORT=${GRPC_BASE_PORT} RAFT_BASE_PORT=${RAFT_BASE_PORT} ./scripts/find-leader.sh"
echo "  GRPC_BASE_PORT=${GRPC_BASE_PORT} ./scripts/client-5-node-raft.sh"
echo "  GRPC_BASE_PORT=${GRPC_BASE_PORT} RAFT_BASE_PORT=${RAFT_BASE_PORT} ./scripts/stop-5-node-raft.sh"
