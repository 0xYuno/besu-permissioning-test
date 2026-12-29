# Hyperledger Besu: does node and account permissioning actually gate anything?

Live test, run against Besu's own binary release, no modified source. Checks
the specific claim: "Besu supports node and account permissioning. Node
permissioning restricts which infrastructure can connect to a network, while
account permissioning controls which addresses can participate."

## Versions
- Besu `26.11.3` (official release tarball), QBFT consensus, chain ID 4004
- Java 25 (`openjdk-25-jre-headless`)
- Python 3 with `web3.py`, used only to sign and send transactions

## Setup
Two nodes on the same machine, same genesis:
- **Node A**: the sole QBFT validator. Runs with
  `--permissions-nodes-config-file-enabled=true` and
  `--permissions-accounts-config-file-enabled=true`, pointed at
  `config/permissions_config.toml`.
- **Node B**: an ordinary second node, *not* on Node A's nodes-allowlist,
  configured (via `static-nodes.json`) to try connecting to Node A.

Two accounts, both funded in the genesis allocation:
- **Alice** — the only address in `accounts-allowlist`.
- **Bob** — funded, but not on the allowlist.

## Results

### Node permissioning
| Check | Result |
|---|---|
| Node B's enode is not in Node A's `nodes-allowlist`; `net_peerCount` on both nodes | `0x0` on both, repeatedly, while Node B kept retrying the static connection |
| Positive control: add Node B's enode via `perm_addNodesToAllowlist`, then `admin_addPeer` | `net_peerCount` becomes `0x1` on both nodes within 15s |

The positive control matters: it rules out a different cause (wrong chain ID,
firewall, wrong key) for the earlier `0x0`. The only thing that changed
between the two states is the allowlist entry.

### Account permissioning
| Sender | On `accounts-allowlist`? | Result |
|---|---|---|
| Alice | Yes | `eth_sendRawTransaction` accepted, transaction mined, receipt `status: 1` |
| Bob | No | Rejected immediately by the RPC layer: `{"code": -32007, "message": "Sender account not authorized to send transactions"}` |
| Alice, after `perm_removeAccountsFromAllowlist` | No (removed at runtime) | Same `-32007` rejection as Bob |

The last row shows the allowlist is checked live, per request, not only at
node startup.

Raw output: [`results/node-permissioning.txt`](results/node-permissioning.txt),
[`results/account-permissioning.txt`](results/account-permissioning.txt),
full node logs in `results/nodeA.log` / `results/nodeB.log`.

## Limits
- Single machine, one validator, QBFT only (IBFT 2.0 was not tested).
- Tests Besu's own config-file allowlists directly. Does not test Besu
  behind a managed platform (Kaleido, Oracle, Taurus) or behind Prividium,
  whose own permissioning layers were tested separately.
- Does not test node permissioning with discovery enabled, or a
  smart-contract-based permissioning scheme (removed from Besu in a later
  version in any case).
- Does not test production-scale validator counts, node churn, or what
  happens under network partition.
- Rejection happens at the JSON-RPC / P2P layer of the node a client talks
  to. This says nothing about a managed service's own additional access
  controls in front of that node.

## Steps to reproduce
Ubuntu 24.04, disposable machine recommended (the script writes into its own
`dataA/`, `dataB/`, `logs/`, `results/` folders and starts two long-running
Besu processes on ports 30303/30304/8545/8546).

```bash
sudo apt-get update && sudo apt-get install -y openjdk-25-jre-headless python3-pip
bash run.sh
```

The script downloads the official Besu 26.11.3 release tarball, starts both
nodes using the exact genesis, keys and `permissions_config.toml` committed
in `config/` (so addresses and enode IDs match this README), runs both
tests, and writes fresh output to `results/`. It kills both Besu processes
when done. Not yet replayed on a second clean machine beyond this one.

### Reproduce on GitHub Actions instead
No local machine needed. Push this repo (or a fork) to GitHub and run the
**"Reproduce Besu permissioning test"** workflow from the Actions tab — it
runs the same `run.sh` on GitHub's own runner and uploads `results/` as a
build artifact.

## Note on scope of local permissioning

Not tested here. Polygon's CDK Besu runbook (`0xPolygon/cdk-besu`, `03-besu-network.md`, commit
`a928a08`) states that Besu checks the local account allowlist when a transaction enters a node's
pool and when that node builds a block, but not when it imports a block another validator produced.
