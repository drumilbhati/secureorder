# Secure-Order: Step-by-Step Run Guide

This guide covers the local development workflow: build the native privacy library, run a single sequencer, and optionally start a five-node Raft cluster.

> **Prototype note:** This is a development/demo project, not a production-ready MEV protection service. The local gRPC setup uses insecure credentials, and the EVM helper scripts documented in the repository may be outdated. Do not use the example Hardhat key or local keys for real funds.

## 1. Prerequisites

### macOS

Install the build tools and runtimes:

```bash
brew install libsodium cmake pkg-config go node
```

### Ubuntu/Debian

```bash
sudo apt update
sudo apt install -y build-essential cmake libsodium-dev pkg-config golang-go nodejs npm
```

Check your versions:

```bash
go version
node --version
npm --version
cmake --version
```

`go.mod` declares Go 1.25.7. Use a Go version compatible with that declaration; the older version guidance elsewhere in the repository may not match the current module file.

## 2. Build the C++ privacy library

Run these commands from the repository root:

```bash
cd cpp
mkdir -p build
cd build
cmake -DCMAKE_INSTALL_PREFIX=. ..
```

Build it. On macOS:

```bash
make -j"$(sysctl -n hw.ncpu)"
```

On Linux:

```bash
make -j"$(nproc)"
```

Install the library into the build directory and return to the repository root:

```bash
make install
cd ../..
```

Confirm the static library was created:

```bash
ls -l cpp/build/lib/libprivacy.a
```

## 3. Install JavaScript dependencies and build Go binaries

Install dependencies used by the smart-contract tooling:

```bash
npm ci
```

Build the sequencer, client, and load-test binaries:

```bash
./scripts/build-local.sh
```

The binaries should now be in `bin/`:

```bash
ls -l bin/sequencer bin/client bin/rpc-loadtest
```

## 4. Run the single-node sequencer and client

Open **Terminal 1**, from the repository root, and start the sequencer:

```bash
./bin/sequencer -batch-size=1
```

The default ordering backend is a local in-memory queue. `-batch-size` is the exact number of transactions the sequencer waits for; the default of 1 makes each request process immediately. For this default, submit one transaction from **Terminal 2**:

Open **Terminal 2**, also from the repository root, and submit a transaction:

```bash
./bin/client -side=BUY -pair=ETH/USDC -amount=1.5 -price=3200
```

The client encrypts its payload using `keys/sequencer_public.key`, submits it over gRPC, waits for processing, and prints the sequence ID and batch commitment. The client defaults to waiting for processing; to receive an admission-only acknowledgement, use:

```bash
./bin/client -wait=false
```

For a batch of 10, restart the sequencer with `-batch-size=10` instead:

```bash
./bin/sequencer -batch-size=10
```

Then admit 10 requests without waiting for processing. Otherwise, the first waiting client blocks until the batch is full, preventing you from submitting the remaining requests:

```bash
for i in $(seq 1 10); do
  ./bin/client -wait=false -payload="TRADE|BUY|ETH/USDC|1.5|3200|$i"
done
```

After the tenth admission, the sequencer processes the batch and logs `Processing batch of 10 transactions...`.

To use a custom payload or a different sequencer address:

```bash
./bin/client -addr=localhost:12345 -payload='TRADE|BUY|ETH/USDC|1.5|3200|1234567890'
```

Stop the sequencer with **Ctrl+C** in Terminal 1.

## 5. Run the five-node Raft demo (optional)

This path demonstrates multiple sequencer nodes and leader-based consensus. Run the commands below from the repository root. Stop any single-node sequencer already using port `12345` first.

Start the cluster:

```bash
./scripts/run-5-node-raft.sh
```

The script starts five servers in the background with `BATCH_SIZE=1` by default. Set `BATCH_SIZE` to configure the exact transactions-per-batch value for all five nodes. For example:

```bash
BATCH_SIZE=10 ./scripts/run-5-node-raft.sh
```

The setting is applied only when nodes start. If a cluster is already running, stop it first; rerunning the launcher reports that nodes are already running and does not change their settings:

```bash
./scripts/stop-5-node-raft.sh
BATCH_SIZE=10 ./scripts/run-5-node-raft.sh
```

Allow a few seconds for leader election, then inspect the leader:

```bash
./scripts/find-leader.sh
```

Submit ten requests through randomly selected nodes. Use `-wait=false` so each client returns after admission instead of waiting for the batch to complete before sending the next request:

```bash
REQUESTS=10 ./scripts/client-5-node-raft.sh -wait=false
```

With `BATCH_SIZE=10`, this fills one batch and you should see `Processing batch of 10 transactions...` in the leader's log. To test another batch, submit ten more requests. For a batch size greater than 10, set `REQUESTS` to that batch size (and use `-wait=false`).

The client script chooses a node for each request. If it reaches a follower, the request is forwarded to the leader. To keep sending requests until you press Ctrl+C, omit `REQUESTS=10`:

```bash
./scripts/client-5-node-raft.sh
```

Stop the client with Ctrl+C if it is running continuously, then stop the servers:

```bash
./scripts/stop-5-node-raft.sh
```

The cluster's local Raft state is retained between runs. Only use `--fresh` if you intentionally want to discard the existing local state:

```bash
./scripts/run-5-node-raft.sh --fresh
```

Logs and local state are stored under `.local/raft-5-.../`. To follow node 1's log:

```bash
tail -f .local/raft-5-12345-7100/logs/node-1.log
```

If the default ports are occupied, use a different gRPC base port consistently:

```bash
GRPC_BASE_PORT=12445 ./scripts/run-5-node-raft.sh
GRPC_BASE_PORT=12445 ./scripts/find-leader.sh
GRPC_BASE_PORT=12445 REQUESTS=10 ./scripts/client-5-node-raft.sh
GRPC_BASE_PORT=12445 ./scripts/stop-5-node-raft.sh
```

## 6. Run the Go tests

From the repository root:

```bash
go test ./...
```

The repository's `npm test` script is currently a placeholder and exits with an error; it is not the project test command.

## 7. Optional: EVM settlement

The optional local EVM flow records **batch commitment hashes** in an `OrderVerifier` contract. It does not execute the decrypted trades; see the scope note below.

### Start a local chain

In **Terminal 1**, from the repository root, start Hardhat and leave it running:

```bash
npx hardhat node
```

The RPC endpoint is `http://127.0.0.1:8545`; the local chain ID is `31337`. This is a development chain on your laptop, not a public blockchain. Its state is held by the running Hardhat process.

### Deploy `OrderVerifier`

In **Terminal 2**, deploy the contract to that running node:

```bash
deploy_output="$(npx hardhat run scripts/deploy-order-verifier.ts --network localhost)"
printf '%s\n' "$deploy_output"
export ORDER_VERIFIER_CONTRACT="$(printf '%s\n' "$deploy_output" | awk '/OrderVerifier deployed at:/ {print $4}')"
test -n "$ORDER_VERIFIER_CONTRACT"
mkdir -p .local/evm
printf '%s\n' "$ORDER_VERIFIER_CONTRACT" > .local/evm/order_verifier.address
```

The deploy command may download the Solidity compiler the first time. Continue when it prints `OrderVerifier deployed at: 0x...`.

### Configure and start the EVM-enabled sequencer

In **Terminal 2**, export the remaining publisher settings. The private key below is Hardhat's publicly known Account #0 key and is only for local testing—never use it with real funds:

```bash
export ORDER_VERIFIER_RPC_URL="http://127.0.0.1:8545"
export ORDER_VERIFIER_CHAIN_ID="31337"
export ORDER_VERIFIER_PRIVATE_KEY="ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
export LD_LIBRARY_PATH="$PWD/cpp/build/lib:${LD_LIBRARY_PATH:-}"
```

Stop the existing cluster, build the EVM-enabled sequencer, and start the cluster from this same shell so its processes inherit the settings:

```bash
./scripts/stop-5-node-raft.sh
CGO_ENABLED=1 go build -tags evm -o bin/sequencer ./cmd/sequencer
BATCH_SIZE=10 ./scripts/run-5-node-raft.sh
```

Submit a full batch without waiting on each individual request:

```bash
REQUESTS=10 ./scripts/client-5-node-raft.sh -wait=false
```

The sequencer log should show `Successfully published batch commitment to EVM`. The Hardhat terminal should show an `OrderVerifier#commitOrder` transaction. The contract address is saved in `.local/evm/order_verifier.address`.

Stopping or restarting **only the sequencer nodes** does not require redeploying the contract; restart the sequencers with the same environment settings and address. Stopping/restarting the Hardhat node normally resets this local chain, so deploy the contract again and refresh `ORDER_VERIFIER_CONTRACT` before restarting the sequencer.

### What the EVM integration does not do

The current sequencer decrypts transactions and publishes a commitment hash, but does not pass decrypted trades to an application or execute them. The `OrderVerifier` contract stores the commitment; it does not receive or execute the batch's transactions. `Processed` means the request was decrypted/handled by the sequencer, not that a trade was executed. Integrating an executor or DEX is a separate step.

The bundled `run-local-evm.sh` and `deploy-local-order-verifier.sh` are outdated for the current Hardhat configuration; use the manual steps above. The Hardhat private key is for local development only.

## Troubleshooting

- **`cannot find -lprivacy` or a C++ linker error:** Build the C++ library in Step 2 first and verify `cpp/build/lib/libprivacy.a` exists.
- **libsodium or `pkg-config` errors:** Install `libsodium`/`libsodium-dev` and `pkg-config`, then rerun CMake from `cpp/build`.
- **Port already in use:** Stop the process using the port, or run the Raft cluster with a different `GRPC_BASE_PORT` as shown above.
- **Client cannot load the public key:** Start the sequencer once first; it creates or loads its key files under `keys/`. Run the client from the repository root or pass `-pubkey` with the correct path.
- **Client times out:** A waiting client cannot complete until its batch is full. Make sure at least `-batch-size` requests are admitted; use `-wait=false` for submissions that need to fill a multi-transaction batch. For the Raft script, configure the value at startup with `BATCH_SIZE=N` and restart the existing cluster to apply it.

## What the demo proves (and does not prove)

The local queue demonstrates encryption/decryption and sequence assignment; the Raft demo demonstrates ordering replicated across a local cluster. The sequence is the order admitted by this sequencer/cluster, not a guarantee of globally fair ordering. Encryption does not by itself prevent censorship, delays, or all forms of MEV. Treat the project as a prototype and describe these limitations accurately.
