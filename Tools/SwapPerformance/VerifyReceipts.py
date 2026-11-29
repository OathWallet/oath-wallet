"""Verify existing public swap and bridge captures using read-only RPCs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import time
import urllib.error
import urllib.request


BNB_RPCS = ("https://bsc-rpc.publicnode.com", "https://bsc-dataseed.bnbchain.org")
SOLANA_RPCS = ("https://api.mainnet-beta.solana.com", "https://solana-rpc.publicnode.com")


def rpc(endpoint, method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    request = urllib.request.Request(endpoint, data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=18) as response:
        envelope = json.load(response)
    if envelope.get("error") or envelope.get("result") is None:
        raise ValueError("RPC could not provide the requested record")
    return envelope["result"]


def check_bnb(endpoint, capture):
    expected = capture["receipt"]
    tx_hash = expected["transactionHash"]
    start = time.monotonic()
    live = rpc(endpoint, "eth_getTransactionReceipt", [tx_hash])
    read_ms = round(1000 * (time.monotonic() - start), 2)
    keys = ("transactionHash", "blockHash", "from", "to", "status", "gasUsed", "effectiveGasPrice")
    log_keys = ("address", "topics", "data")
    def logs(receipt):
        return [tuple(event[k] for k in log_keys) for event in receipt["logs"]]
    if live["status"] != "0x1" or any(live[k] != expected[k] for k in keys) or logs(live) != logs(expected):
        raise ValueError("Mined receipt differs from capture")
    transaction = rpc(endpoint, "eth_getTransactionByHash", [tx_hash])
    if any(transaction[k] != capture["transaction"][k] for k in ("from", "to", "input", "value", "blockHash")):
        raise ValueError("Mined transaction differs from capture")
    block = rpc(endpoint, "eth_getBlockByHash", [live["blockHash"], False])
    gas = int(live["gasUsed"], 16)
    return dict(receiptReadMs=read_ms, blockTime=int(block["timestamp"], 16), gasUsed=gas,
                feeWei=str(gas * int(live["effectiveGasPrice"], 16)))


def check_solana(endpoint, capture):
    expected = capture["solana"]
    signature = capture["status"]["sending"]["txHash"]
    options = {"commitment": "finalized", "encoding": "jsonParsed", "maxSupportedTransactionVersion": 0}
    start = time.monotonic()
    live = rpc(endpoint, "getTransaction", [signature, options])
    read_ms = round(1000 * (time.monotonic() - start), 2)
    if live["transaction"]["signatures"][0] != signature or live["meta"]["err"] is not None:
        raise ValueError("Finalized transaction differs from capture")
    if any(live[k] != expected[k] for k in ("slot", "blockTime", "transaction")):
        raise ValueError("Finalized block or instructions differ from capture")
    if any(live["meta"][k] != expected["meta"][k] for k in ("fee", "preBalances", "postBalances")):
        raise ValueError("Finalized balances differ from capture")
    return dict(receiptReadMs=read_ms, blockTime=live["blockTime"], feeLamports=live["meta"]["fee"])


def verify(case, endpoints, check, capture):
    for endpoint in endpoints:
        try:
            return {"case": case, "verified": True, **check(endpoint, capture)}
        except urllib.error.HTTPError as error:
            outcome = f"HTTP {error.code}"
        except (OSError, ValueError, KeyError, TypeError) as error:
            outcome = type(error).__name__
    return {"case": case, "verified": False, "outcome": outcome}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("swap", "bridge", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    swap, bridge = (json.loads(p.read_text()) for p in (args.swap, args.bridge))
    with ThreadPoolExecutor(max_workers=3) as group:
        checks = [group.submit(verify, "BNB to USDT swap", BNB_RPCS, check_bnb, swap),
                  group.submit(verify, "Solana bridge BNB payout", BNB_RPCS, check_bnb, bridge),
                  group.submit(verify, "Solana bridge source", SOLANA_RPCS, check_solana, bridge)]
        results = [check.result() for check in checks]
    args.output.write_text(json.dumps(results, indent=2) + "\n")
    return 0 if all(item["verified"] for item in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
