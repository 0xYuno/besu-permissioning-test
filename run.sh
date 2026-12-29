#!/usr/bin/env bash
# Reproduces the Besu node/account permissioning test using the exact
# genesis, keys and permissions_config.toml committed in config/, so
# addresses and enode IDs match this README exactly.
set -euo pipefail
cd "$(dirname "$0")"

BESU_VERSION=26.11.3
if [ ! -d "besu-${BESU_VERSION}" ]; then
  curl -sL "https://github.com/hyperledger/besu/releases/download/${BESU_VERSION}/besu-${BESU_VERSION}.tar.gz" -o besu.tar.gz
  tar xzf besu.tar.gz
fi
B="$(pwd)/besu-${BESU_VERSION}/bin/besu"

if ! command -v java >/dev/null || [[ "$(java -version 2>&1 | grep -oE '"[0-9]+' | tr -d '"')" -lt 25 ]]; then
  echo "Needs a Java 25 JRE/JDK on PATH (openjdk-25-jre-headless on Ubuntu)."
  exit 1
fi
pip show web3 >/dev/null 2>&1 || pip install web3 --break-system-packages -q

rm -rf dataA dataB logs; mkdir -p dataA dataB logs
VALIDATOR_ADDR=0x1afcdf31d0de1023ecde4f27012c3b4f5f50774a

echo "=== starting Node A (validator, permissioning enabled) ==="
nohup "$B" --data-path=dataA \
  --genesis-file=config/genesis.json \
  --node-private-key-file=config/validator.key \
  --p2p-port=30303 --p2p-host=127.0.0.1 \
  --rpc-http-enabled --rpc-http-port=8545 --rpc-http-host=127.0.0.1 \
  --rpc-http-api=ETH,NET,WEB3,ADMIN,PERM,QBFT \
  --host-allowlist="*" --min-gas-price=0 \
  --permissions-nodes-config-file-enabled=true --permissions-nodes-config-file=config/permissions_config.toml \
  --permissions-accounts-config-file-enabled=true --permissions-accounts-config-file=config/permissions_config.toml \
  --discovery-enabled=false \
  > logs/nodeA.log 2>&1 &
PID_A=$!
sleep 12

echo "=== starting Node B (not on the allowlist), pointed at Node A via static-nodes ==="
cp config/static-nodes.json dataB/static-nodes.json
nohup "$B" --data-path=dataB \
  --genesis-file=config/genesis.json \
  --node-private-key-file=config/nodeB.key \
  --p2p-port=30304 --p2p-host=127.0.0.1 \
  --rpc-http-enabled --rpc-http-port=8546 --rpc-http-host=127.0.0.1 \
  --rpc-http-api=ETH,NET,WEB3,ADMIN \
  --host-allowlist="*" --discovery-enabled=false --min-gas-price=0 \
  > logs/nodeB.log 2>&1 &
PID_B=$!
sleep 10

rpc() { curl -s -X POST --data "$2" "http://127.0.0.1:$1"; echo; }

{
echo "### 1. Node permissioning: Node B is NOT on the allowlist"
echo "perm_getNodesAllowlist (Node A):"
rpc 8545 '{"jsonrpc":"2.0","method":"perm_getNodesAllowlist","params":[],"id":1}'
echo "net_peerCount (Node A), expect 0x0:"
rpc 8545 '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}'
echo "net_peerCount (Node B), expect 0x0:"
rpc 8546 '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}'

echo
echo "### 2. Positive control: add Node B to the allowlist, confirm it now connects"
rpc 8545 '{"jsonrpc":"2.0","method":"perm_addNodesToAllowlist","params":[["enode://4374c2342120de87aad51dcc95e7385b216e8ea39bf0ca80708a341658d10d60013f3f5db3e572d13c50d9932e310b8c1d791f7c0136a06455b5921bb05c30a2@127.0.0.1:30304"]],"id":1}'
# force an immediate reconnect attempt rather than waiting for Node B's own retry timer
rpc 8545 '{"jsonrpc":"2.0","method":"admin_addPeer","params":["enode://4374c2342120de87aad51dcc95e7385b216e8ea39bf0ca80708a341658d10d60013f3f5db3e572d13c50d9932e310b8c1d791f7c0136a06455b5921bb05c30a2@127.0.0.1:30304"],"id":1}'
sleep 15
echo "net_peerCount (Node A) after allowlisting Node B, expect 0x1:"
rpc 8545 '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}'
echo "net_peerCount (Node B) after allowlisting, expect 0x1:"
rpc 8546 '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}'

echo
echo "### 3. Account permissioning: Alice is on accounts-allowlist, Bob is not"
rpc 8545 '{"jsonrpc":"2.0","method":"perm_getAccountsAllowlist","params":[],"id":1}'
} 2>&1 | tee results/node-permissioning.txt

python3 - <<'PYEOF' 2>&1 | tee results/account-permissioning.txt
import json, time
from web3 import Web3
w3 = Web3(Web3.HTTPProvider("http://127.0.0.1:8545"))
accs = json.load(open("config/accounts.json"))
chain_id = 4004

def send(name, label):
    acct = accs[name]
    nonce = w3.eth.get_transaction_count(acct['address'])
    tx = {'to': accs['carol_node_only']['address'], 'value': 1, 'gas': 21000,
          'gasPrice': 0, 'nonce': nonce, 'chainId': chain_id}
    signed = w3.eth.account.sign_transaction(tx, acct['key'])
    try:
        h = w3.eth.send_raw_transaction(signed.raw_transaction)
        time.sleep(4)
        r = w3.eth.get_transaction_receipt(h)
        print(f"{label}: SENT and executed, status={r.status}, hash={h.hex()}")
    except Exception as e:
        print(f"{label}: REJECTED -> {e}")

print("--- Alice (in accounts-allowlist) ---")
send('alice_allowed', 'Alice')
print("--- Bob (NOT in accounts-allowlist) ---")
send('bob_not_allowed', 'Bob')

print("--- removing Alice from the allowlist, retrying her transaction ---")
import subprocess
subprocess.run(['curl', '-s', '-X', 'POST', '--data',
  '{"jsonrpc":"2.0","method":"perm_removeAccountsFromAllowlist","params":[["0x0c3b42cB9E9a44C315fC4EB5C9b4d3b07c40da28"]],"id":1}',
  'http://127.0.0.1:8545'])
print()
send('alice_allowed', 'Alice (after removal from allowlist)')
PYEOF

kill -9 $PID_A $PID_B 2>/dev/null || true
cp logs/nodeA.log logs/nodeB.log results/ 2>/dev/null || true
echo
echo "Done. See results/node-permissioning.txt and results/account-permissioning.txt"
