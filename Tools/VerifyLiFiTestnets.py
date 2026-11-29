"""Execute a small LI.FI transfer on a disposable testnet account or its isolated fork.

The default broadcasts only to a loopback Anvil fork. --public-testnet enables
the five named public testnets. A pass requires an on-chain receipt and the
quoted output token balance increase. Wallet material is never printed.
"""
import argparse
import concurrent.futures
import json
import os
import re
import select
import socket
import subprocess
import time
import urllib.parse


NETWORKS = {
    11155111: ("Ethereum Sepolia", "https://sepolia.gateway.tenderly.co"),
    11155420: ("OP Sepolia", "https://sepolia.optimism.io"),
    421614: ("Arbitrum Sepolia", "https://sepolia-rollup.arbitrum.io/rpc"),
    84532: ("Base Sepolia", "https://sepolia.base.org"),
    5042002: ("Arc Testnet", "https://rpc.drpc.testnet.arc.io"),
}
ZERO = "0x" + "0" * 40


def command(args, timeout=65):
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
    if p.returncode:
        # CLI errors can contain a request body or a signed transaction.
        reasons = ["insufficient funds", "execution reverted", "nonce too low", "unsupported transaction type",
                   "failed to estimate gas", "missing trie node", "timed out", "rate limit", "precompile"]
        category = next((reason for reason in reasons if reason in p.stderr.lower()), None)
        raise ValueError("command failed: " + " ".join(args[:2]) + (" (" + category + ")" if category else ""))
    return p.stdout.strip()


def api(base, path, params):
    url = base + "/" + path + "?" + urllib.parse.urlencode(params)
    result = command(["curl", "-sS", "--compressed", "--max-time", "30", "-w", "\n%{http_code}", url])
    data, status = result.rsplit("\n", 1)
    return int(status), json.loads(data)


def rpc(url, method, args):
    payload = json.dumps({"jsonrpc": "2.0", "method": method, "params": args, "id": 1})
    result = json.loads(command(["curl", "-fsS", "--compressed", "--max-time", "20", "-H", "Content-Type: application/json",
                                 "--data-binary", payload, url]))
    if "error" in result:
        raise ValueError("RPC error: " + method + " " + str(result["error"].get("code")))
    return result["result"]


def token_balance(url, token, owner):
    value = rpc(url, "eth_call", [{"to": token, "data": "0x70a08231" + owner[2:].lower().zfill(64)}, "latest"])
    return int(value, 16)


def verify_chain(chain, opts, info, tokens, owner):
    name, public_rpc = NETWORKS[chain]
    environment = "public testnet" if opts.public_testnet else "isolated testnet fork"
    if opts.simulate:
        environment = "public RPC simulation with a test balance override"
    row = {"chain": name, "chainID": chain, "environment": environment}
    fork = None
    signer = None
    try:
        if int(rpc(public_rpc, "eth_chainId", []), 16) != chain:
            raise ValueError("upstream chain ID mismatch")
        url = public_rpc
        if not opts.public_testnet and not opts.simulate:
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                port = s.getsockname()[1]
            fork = subprocess.Popen(["anvil", "--host", "127.0.0.1", "--port", str(port), "--fork-url", public_rpc,
                                      "--chain-id", str(chain), "--accounts", "0", "--silent"],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            url = "http://127.0.0.1:" + str(port)
            for _ in range(65):
                if fork.poll() is not None:
                    raise ValueError("fork startup failed")
                try:
                    if int(rpc(url, "eth_chainId", []), 16) == chain:
                        break
                except (ValueError, subprocess.TimeoutExpired):
                    pass
                time.sleep(.25)
            else:
                raise ValueError("fork did not become ready")
            if opts.native_fork:
                signer = subprocess.Popen([opts.native_validator, "--execute-fork", str(port)], text=True,
                                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                if not select.select([signer.stdout], [], [], 20)[0]:
                    raise ValueError("native fork signer startup timed out")
                owner = signer.stdout.readline().strip()
                if not re.fullmatch(r"0x[0-9a-fA-F]{40}", owner):
                    raise ValueError("native fork signer unavailable")
        row["publicBalanceAtomic"] = str(int(rpc(public_rpc, "eth_getBalance", [owner, "latest"]), 16))
        native = info["nativeToken"]
        amount = 100_000 if chain == 5042002 else 100_000_000_000_000
        candidates = [t for symbol in (["EURC"] if chain == 5042002 else ["USDC", "EURC", "USDT", "RLUSD", "WETH"])
                      for t in tokens if t["symbol"] == symbol and t["address"] != native["address"]]
        quote = None
        for token in candidates:
            args = {"fromChain": chain, "toChain": chain, "fromAddress": owner, "toAddress": owner,
                    "fromAmount": str(amount), "fromToken": native["address"], "toToken": token["address"]}
            status, data = api(opts.api, "quote", args)
            if status == 404 and data.get("code") == 1002:
                continue
            if status != 200:
                raise ValueError("quote HTTP " + str(status))
            action = data["action"]
            tx = data["transactionRequest"]
            diamond = info["diamondAddress"].lower()
            if not (tx["to"].lower() == diamond and tx["from"].lower() == owner.lower() and
                    tx["chainId"] == action["fromChainId"] == action["toChainId"] == chain and
                    action["fromAddress"].lower() == action["toAddress"].lower() == owner.lower() and
                    action["fromToken"]["address"].lower() == native["address"].lower() and
                    action["toToken"]["address"].lower() == token["address"].lower() and
                    action["fromAmount"] == str(amount) and int(data["estimate"]["toAmountMin"]) > 0 and
                    int(tx["value"], 16) <= amount and re.fullmatch(r"0x(?:[0-9a-fA-F]{2}){4,65536}", tx["data"])):
                raise ValueError("quote does not match test intent")
            quote = data
            break
        if not quote:
            raise ValueError("no executable quote")
        row.update(tool=quote["tool"], pair=native["symbol"] + " → " + token["symbol"])
        approval = None
        if native["address"].lower() != ZERO and int(tx["value"], 16) == 0:
            if quote["estimate"]["approvalAddress"].lower() != diamond:
                raise ValueError("unexpected approval spender")
            approval = "0x095ea7b3" + diamond[2:].zfill(64) + hex(amount)[2:].zfill(64)
        if opts.native_validator:
            terms = {"source": info, "destination": info, "fromToken": native, "toToken": token, "sender": owner,
                     "recipient": owner, "amount": str(amount), "minimum": quote["estimate"]["toAmountMin"], "quote": quote}
            validated = subprocess.run([opts.native_validator], input=json.dumps(terms), capture_output=True, text=True, timeout=15)
            if validated.returncode != 0:
                raise ValueError("native app rejected the quote")
            calls = json.loads(validated.stdout)
            native_call = calls["swap"]
            if native_call["to"].lower() != tx["to"].lower() or native_call["data"].lower() != tx["data"].lower() or int(native_call["value"]) != int(tx["value"], 16):
                raise ValueError("native call differs from provider quote")
            tx = {"to": native_call["to"], "data": native_call["data"], "value": hex(int(native_call["value"]))}
            cap = calls.get("approval")
            if bool(cap) != bool(approval) or cap and (cap["data"] != approval.lower() or cap["to"].lower() != native["address"].lower() or cap["value"] != "0"):
                raise ValueError("native approval differs from exact input")
            approval = cap["data"] if cap else None
            row["nativeCallValidated"] = True
        if opts.simulate:
            read = {"from": owner, "to": token["address"], "gas": "0x186a0",
                    "data": "0x70a08231" + owner[2:].lower().zfill(64)}
            calls = [read]
            if approval:
                calls.append({"from": owner, "to": native["address"], "data": approval, "gas": "0x30d40"})
            calls += [{"from": owner, "to": tx["to"], "value": tx["value"], "data": tx["data"], "gas": "0x2dc6c0"}, read]
            block = {"stateOverrides": {owner: {"balance": hex(10**19)}}, "calls": calls}
            traces = rpc(public_rpc, "eth_simulateV1", [{"blockStateCalls": [block], "validation": False}, "latest"])[0]["calls"]
            if len(traces) != len(calls) or not all(int(call["status"], 16) == 1 for call in traces):
                raise ValueError("public simulation reverted")
            delta = int(traces[-1]["returnData"], 16) - int(traces[0]["returnData"], 16)
            if delta < int(quote["estimate"]["toAmountMin"]):
                raise ValueError("simulated destination balance below minimum")
            row.update(receivedAtomic=str(delta), minimumAtomic=quote["estimate"]["toAmountMin"],
                       result="SIMULATED WRAP" if quote["tool"] == "wrapper" else "SIMULATED SWAP")
            return row
        if opts.public_testnet and int(row["publicBalanceAtomic"]) == 0:
            row["result"] = "UNFUNDED"
            return row
        if fork:
            rpc(url, "anvil_setBalance", [owner, hex(10 ** 19)])

        def send(to, calldata, value=0):
            if int(rpc(url, "eth_chainId", []), 16) != chain:
                raise ValueError("signing chain changed")
            receipt = json.loads(command(["cast", "send", "--rpc-url", url, "--chain", str(chain),
                                          "--keystore", opts.keystore, "--password-file", opts.password_file,
                                          "--confirmations", "1", "--timeout", "60", "--json", "--data", calldata,
                                          "--value", str(value), to], timeout=80))
            if int(str(receipt["status"]), 0) != 1 or receipt["from"].lower() != owner.lower() or receipt["to"].lower() != to.lower():
                raise ValueError("transaction receipt did not confirm")
            return receipt["transactionHash"]

        if approval:
            if token_balance(url, native["address"], owner) < amount:
                row["result"] = "INSUFFICIENT TOKEN BALANCE"
                return row
            row["stage"] = "token approval"
            if not signer:
                send(native["address"], approval)
        before = token_balance(url, token["address"], owner)
        row["stage"] = "swap receipt"
        if signer:
            digest, error = signer.communicate(json.dumps(terms), timeout=110)
            digest = digest.strip()
            if signer.returncode != 0 or not re.fullmatch(r"0x[0-9a-fA-F]{64}", digest):
                raise ValueError("native signer or broadcast failed" + (": " + error.strip() if re.fullmatch(r"Native check failed \([A-Za-z0-9_.]+\)\s*", error) else ""))
            receipt = rpc(url, "eth_getTransactionReceipt", [digest])
            for _ in range(20):
                if receipt: break
                time.sleep(.25)
                receipt = rpc(url, "eth_getTransactionReceipt", [digest])
            if not receipt: raise ValueError("native signed transaction has no mined receipt")
            if int(receipt["status"], 16) != 1: raise ValueError("native signed transaction reverted")
            if receipt["from"].lower() != owner.lower() or receipt["to"].lower() != tx["to"].lower():
                raise ValueError("native receipt account or contract mismatch")
            row.update(transaction=digest, nativeSignerConfirmed=True)
        else:
            row["transaction"] = send(tx["to"], tx["data"], int(tx["value"], 16))
        row["stage"] = "output balance"
        received = token_balance(url, token["address"], owner) - before
        row["receivedAtomic"] = str(received)
        row["minimumAtomic"] = quote["estimate"]["toAmountMin"]
        if received < int(quote["estimate"]["toAmountMin"]):
            raise ValueError("destination balance increase below minimum")
        row["result"] = "CONFIRMED WRAP" if quote["tool"] == "wrapper" else "CONFIRMED SWAP"
    except (ValueError, TypeError, KeyError, subprocess.TimeoutExpired, OSError) as e:
        row["result"] = "UNVERIFIED"
        row["reason"] = str(e) if type(e) is ValueError and "0x" not in str(e) and len(str(e)) < 90 else type(e).__name__
    finally:
        if signer and signer.poll() is None:
            signer.kill()
            signer.communicate()
        if fork:
            fork.terminate()
            try:
                fork.wait(timeout=5)
            except subprocess.TimeoutExpired:
                fork.kill()
                fork.wait()
    return row


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keystore")
    parser.add_argument("--password-file")
    parser.add_argument("--address", help="Public disposable address for unsigned simulation")
    parser.add_argument("--native-validator", help="Path to the compiled CheckNativeLiFi Swift host tool")
    parser.add_argument("--api", default="http://127.0.0.1:18974/v1")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--public-testnet", action="store_true")
    mode.add_argument("--native-fork", action="store_true", help="Exercise the native fee, signer and broadcast path on a local testnet fork")
    mode.add_argument("--simulate", action="store_true", help="Use eth_simulateV1 on a public testnet without broadcasting")
    parser.add_argument("--chain", type=int, choices=NETWORKS, action="append")
    opts = parser.parse_args()
    if opts.native_fork:
        if not opts.native_validator:
            parser.error("--native-fork requires --native-validator")
        owner = None
    elif opts.simulate:
        if not re.fullmatch(r"0x[0-9a-fA-F]{40}", opts.address or ""):
            parser.error("--simulate requires a public --address")
        owner = opts.address
    else:
        if not opts.keystore or not opts.password_file:
            parser.error("execution requires --keystore and --password-file")
        if os.stat(opts.password_file).st_mode & 0o077:
            parser.error("password file must be readable only by its owner")
        owner = command(["cast", "wallet", "address", "--keystore", opts.keystore, "--password-file", opts.password_file])
    selected = list(dict.fromkeys(opts.chain or NETWORKS))
    status, chains = api(opts.api, "chains", {"chainTypes": "EVM"})
    if status != 200:
        parser.error("chain lookup failed")
    directory = {c["id"]: c for c in chains["chains"] if c["mainnet"] is False}
    status, token_data = api(opts.api, "tokens", {"chains": ",".join(map(str, selected)), "minPriceUSD": "0"})
    if status != 200:
        parser.error("token lookup failed")
    def run(chain):
        return verify_chain(chain, opts, directory[chain], token_data["tokens"][str(chain)], owner)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(run, selected))
    print(json.dumps(results, indent=2))
    raise SystemExit(0 if all(r["result"].startswith("SIMULATED" if opts.simulate else "CONFIRMED") for r in results) else 1)
