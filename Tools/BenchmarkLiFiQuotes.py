"""Time unsigned production LI.FI requests. Writes only route economics and timing."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
import json
from pathlib import Path
import time
import threading
import urllib.error
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
EVM = "0x000000000000000000000000000000000000dEaD"
SOL = "FVen3X669xLzsi6N2V91DoiyzHzg1uAgqiT8jZ9nS96Z"
SOL_ID = 1151111081099710
OTHER_FAMILIES = {SOL_ID, 20000000000001, 728126428, 1201081091099710, 9270000000000000}


def same_address(chain, actual, expected):
    if not isinstance(actual, str):
        return False
    return actual == expected if chain in OTHER_FAMILIES else actual.lower() == expected.lower()


def matches_token(token, chain, address):
    return token.get("chainId") == chain and same_address(chain, token.get("address"), address)


def has_payout(estimate):
    amount, minimum = estimate.get("toAmount"), estimate.get("toAmountMin")
    return all(isinstance(n, str) and n.isascii() and n.isdigit() for n in (amount, minimum)) and 0 < int(minimum) <= int(amount)


def catalog_cases(catalog):
    """The bundled asset identities, amounts and public example accounts used by the original sweep."""
    owners = {"SVM": SOL, "UTXO": "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa",
              "TVM": "TBXSw8fM4jpQkGc6zZjsVABFpVN7UvXPdV",
              "STL": "GDLVVGABQKYQVN6VJP7NHSLEA45A5YLS6PNKMIZFV4BBU2HXA5IRVHUR", "MVM": "0x" + "11" * 32}
    units = {"ETH": ".01", "BNB": ".03", "BTC": ".001", "SOL": ".1", "HYPE": "1", "AVAX": "1",
             "OKB": "1", "XLM": "100", "TRX": "200", "SUI": "10", "FLR": "1000", "POL": "100"}
    listings = catalog["tokens"]
    bsc_token = next(t["address"] for t in listings["56"] if t["symbol"] == "USDT")
    eth_token = next(t["address"] for t in listings["1"] if t["symbol"] == "USDC")
    jobs, skipped = [], []
    for network in catalog["chains"]:
        chain, token = network["id"], network["nativeToken"]
        owner = owners.get(network["chainType"], EVM)
        source = (chain, token["address"], owner)
        amount = str(int(Decimal(units.get(token["symbol"], "10")) * 10**token["decimals"]))
        outputs = [t for t in listings.get(str(chain), []) if not same_address(chain, t["address"], token["address"])]
        if outputs:
            dest = outputs[0]
            jobs.append((chain, "swap", (token["symbol"] + " to " + dest["symbol"], source, (chain, dest["address"], owner), amount)))
        else:
            skipped.append({"chain": chain, "kind": "swap", "reason": "no distinct bundled wallet asset"})
        receiver = (56, bsc_token, EVM) if chain != 56 else (1, eth_token, EVM)
        jobs.append((chain, "bridge", (token["symbol"] + (" to USDT on BNB" if chain != 56 else " to USDC on Ethereum"),
                                      source, receiver, amount)))
    return jobs, skipped


def check_catalog(catalog, origin, output):
    """One matched, unsigned executable request per order policy across all bundled networks."""
    jobs, skipped = catalog_cases(catalog)
    prior = json.loads(output.read_text())["observations"] if output.is_file() else []
    known = {(r["chain"], r["kind"], r["order"]): r for r in prior}
    pacing = threading.Lock()
    next_request = 0.0
    def next_slot():
        nonlocal next_request
        with pacing:
            start = max(time.monotonic(), next_request)
            next_request = start + 1.2
        time.sleep(max(0, start - time.monotonic()))

    quota = threading.Event()
    def probe(item):
        index, (chain, kind, case) = item
        rows = []
        for payout in ([False, True] if index % 2 == 0 else [True, False]):
            policy = "payout" if payout else "default"
            previous = known.get((chain, kind, policy))
            if previous and previous["outcome"] not in ("http_429", "skipped_after_rate_limit"):
                rows.append(previous)
                continue
            if quota.is_set():
                result = {"case": case[0], "outcome": "skipped_after_rate_limit"}
            else:
                next_slot()
                result = measure(case, "quote", payout, origin)
                if result["outcome"] == "http_429":
                    quota.set()
            if previous and previous["outcome"] == "http_429":
                result["previousOutcome"] = "http_429"
            rows.append(dict(result, chain=chain, kind=kind, order=policy, inputAtomic=case[3]))
        return rows
    observations = dict(known)
    with ThreadPoolExecutor(max_workers=2) as pool:
        for pair in pool.map(probe, enumerate(jobs)):
            observations.update({(r["chain"], r["kind"], r["order"]): r for r in pair})
            output.write_text(json.dumps({"observations": list(observations.values()), "unsupported": skipped}, indent=2) + "\n")


def quote_request(case, endpoint, payout_order, origin, *, account_bound=True, allow_switch_chain=False):
    label, source, dest, amount = case
    s_id, s_addr, sender = source
    d_id, d_addr, recipient = dest
    options = {"integrator": "oath-wallet", "slippage": 0.005}
    if payout_order:
        options["order"] = "CHEAPEST"
    if endpoint == "advanced/routes":
        options.update(gasless=False, allowSwitchChain=allow_switch_chain)
        body = dict(fromChainId=s_id, toChainId=d_id, fromTokenAddress=s_addr,
                    toTokenAddress=d_addr, fromAmount=amount, options=options)
        if account_bound:
            body.update(fromAddress=sender, toAddress=recipient)
        request = urllib.request.Request(origin + "/v1/advanced/routes", json.dumps(body).encode(),
                                         headers={"Content-Type": "application/json"})
    else:
        query = dict(fromChain=s_id, toChain=d_id, fromToken=s_addr, toToken=d_addr, fromAmount=amount,
                     fromAddress=sender, toAddress=recipient, **options)
        if s_id == SOL_ID:
            query["svmMaxSupportedTransactionVersion"] = "0"
        request = urllib.request.Request(origin + "/v1/quote?" + urllib.parse.urlencode(query))
    request.add_header("User-Agent", "OathWallet/5.1.3 (unsigned quote benchmark)")
    request.add_header("Accept", "application/json")
    return request


def measure(case, endpoint, payout_order, origin):
    label, (s_id, s_addr, sender), (d_id, d_addr, recipient), amount = case
    request = quote_request(case, endpoint, payout_order, origin)
    record = {"case": label, "endpoint": endpoint}
    start = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=35) as response:
            payload = json.load(response)
        if endpoint == "advanced/routes":
            candidates = [r for r in payload.get("routes", []) if len(r["steps"]) == 1 and has_payout(r)
                          and r["fromChainId"] == s_id and r["toChainId"] == d_id
                          and matches_token(r["fromToken"], s_id, s_addr)
                          and matches_token(r["toToken"], d_id, d_addr) and r["fromAmount"] == amount]
            result = (max(candidates, key=lambda r: int(r["toAmount"])) if payout_order else candidates[0]) if candidates else {}
        else:
            action = payload.get("action", {})
            exact = (action.get("fromAmount") == amount and action.get("fromChainId") == s_id and action.get("toChainId") == d_id
                     and matches_token(action.get("fromToken", {}), s_id, s_addr)
                     and matches_token(action.get("toToken", {}), d_id, d_addr)
                     and same_address(s_id, action.get("fromAddress"), sender) and same_address(d_id, action.get("toAddress"), recipient)
                     and bool(payload.get("transactionRequest", {}).get("data")) and has_payout(payload.get("estimate", {})))
            result = payload["estimate"] if exact else {}
        record["outcome"] = "quoted" if result.get("toAmount") else "no_eligible_route"
        if result.get("toAmount"):
            record.update(payout=result["toAmount"], minimum=result["toAmountMin"])
    except urllib.error.HTTPError as exc:
        record["outcome"] = "http_" + str(exc.code)
        try:
            record["providerCode"] = int(json.load(exc)["code"])
        except (ValueError, TypeError, KeyError):
            pass
    except (TimeoutError, OSError, ValueError) as exc:
        record["outcome"] = type(exc).__name__
    record["ms"] = round((time.monotonic() - start) * 1000, 2)
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local", action="store_true", help="use the existing loopback partner service")
    parser.add_argument("--families", action="store_true", help="include every supported source family")
    parser.add_argument("--all-networks", action="store_true", help="probe default and payout ordering for every bundled source network")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--order", choices=["default", "payout"])
    parser.add_argument("--pause", type=int, default=25, help="seconds between rounds")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    catalog = json.loads((ROOT / "OathApp/Resources/LiFiSwapDefaults.json").read_text())
    origin = "http://127.0.0.1:18974" if args.local else "https://li.quest"
    if args.all_networks:
        check_catalog(catalog, origin, args.output)
        return
    if args.order is None:
        parser.error("--order is required for repeated quote comparisons")
    def asset(chain, symbol, sender=EVM):
        info = next(c for c in catalog["chains"] if c["id"] == chain)
        token = next(t for t in [info["nativeToken"], *catalog["tokens"].get(str(chain), [])] if t["symbol"] == symbol)
        return chain, token["address"], sender
    eth, bnb, usdt = asset(1, "ETH"), asset(56, "BNB"), asset(56, "USDT")
    cases = [("BNB to USDT on BNB", bnb, usdt, "10000000000000000"),
             ("ETH to USDC on Ethereum", eth, asset(1, "USDC"), "10000000000000000"),
             ("SOL to USDT on BNB", asset(SOL_ID, "SOL", SOL), usdt, "100000000"),
             ("ETH to BNB", eth, bnb, "10000000000000000")]
    if args.families:
        # Public example addresses used only for unsigned API requests.
        cases.extend([
            ("SOL to USDC on Solana", asset(SOL_ID, "SOL", SOL), asset(SOL_ID, "USDC", SOL), "100000000"),
            ("BTC to USDT on BNB", asset(20000000000001, "BTC", "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"), usdt, "100000"),
            ("TRX to USDT on BNB", asset(728126428, "TRX", "TBXSw8fM4jpQkGc6zZjsVABFpVN7UvXPdV"), usdt, "200000000"),
            ("XLM to USDT on BNB", asset(1201081091099710, "XLM", "GDLVVGABQKYQVN6VJP7NHSLEA45A5YLS6PNKMIZFV4BBU2HXA5IRVHUR"), usdt, "1000000000"),
            ("SUI to USDT on BNB", asset(9270000000000000, "SUI", "0x" + "11" * 32), usdt, "10000000000"),
        ])
    rows = []
    blocked = set()
    with ThreadPoolExecutor(max_workers=2) as pool:
        for iteration in range(args.rounds):
            jobs = [(c, endpoint) for c in cases for endpoint in ("advanced/routes", "quote") if endpoint not in blocked]
            results = list(pool.map(lambda job: measure(*job, args.order == "payout", origin), jobs))
            for row in results:
                row["round"] = iteration + 1
                if row["outcome"] == "http_429":
                    blocked.add(row["endpoint"])
            rows.extend(results)
            args.output.write_text(json.dumps(rows, indent=2) + "\n")
            if len(blocked) == 2:
                break
            if iteration + 1 < args.rounds:
                time.sleep(args.pause)
    from collections import Counter
    print(args.order, len(rows), dict(Counter(r["outcome"] for r in rows)))

if __name__ == "__main__":
    main()
