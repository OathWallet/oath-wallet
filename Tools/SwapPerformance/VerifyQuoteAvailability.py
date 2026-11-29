"""Replay failed benchmark pairs against the read-only LI.FI quote and route endpoints."""
import argparse
import base64
from collections import Counter
from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import BenchmarkLiFiQuotes as benchmark


def observe(request):
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            status, data = response.status, response.read(4_000_001)
    except urllib.error.HTTPError as error:
        status, data = error.code, error.read(4_000_001)
    except OSError as error:
        return {}, {"transport": type(error).__name__}
    meta = {"http": status, "milliseconds": round((time.monotonic() - started) * 1000)}
    try:
        result = json.loads(data) if len(data) <= 4_000_000 else None
        return (result, meta) if isinstance(result, dict) else ({}, dict(meta, invalidResponse=True))
    except (ValueError, UnicodeError):
        return {}, dict(meta, invalidResponse=True)


def conditions(payload):
    # Preserve actionable evidence without exporting addresses, provider messages or transaction bytes.
    info = payload.get("errors") or payload.get("unavailableRoutes") or {}
    top = str(payload.get("message", ""))
    filtered = [str(item.get("reason", "")) for item in info.get("filteredOut", [])]
    tools = Counter()
    messages = [top, *filtered]
    for path in info.get("failed", []):
        for group in (path.get("subpaths") or {}).values():
            for item in group:
                tools[(item.get("tool", ""), item.get("code", ""))] += 1
                messages.append(str(item.get("message", "")))
    patterns = {"transferFromFailed": "TransferFromFailed()", "unlinkedSeiAccount": "not linked to the original SEI",
                "stellarSenderUnfunded": "sender account is not funded", "toolRPCUnavailable": "resolve RPC provider",
                "destinationSignatureFiltered": "signature on the destination chain", "providerMinimum100USD": "minimum swap amount is $100",
                "implicitSourceSwapUnavailable": "Implicit source swaps", "providerSlippage": "Slippage too large",
                "slippageMismatch": ") does not match expected slippage ",
                "invalidRecipient": "recipient is not valid", "timeout": "processing time", "transactionConstructionFailed": "generate a tx"}
    return {"providerCode": payload.get("code"),
            "signals": [name for name, term in patterns.items() if any(term.lower() in s.lower() for s in messages)],
            "toolErrors": [{"tool": t, "code": c, "count": n} for (t, c), n in sorted(tools.items())]}


def summarize(payload, case, chains, tokens, endpoint):
    _, (s, st, owner), (d, dt, recipient), amount = case
    def matches(item, chain, address):
        return benchmark.matches_token(item, chain, address) and item.get("decimals") == tokens[(chain, address)]["decimals"]
    def terms(action, estimate):
        return (action.get("fromChainId") == s and action.get("toChainId") == d and action.get("fromAmount") == amount
                and matches(action.get("fromToken", {}), s, st) and matches(action.get("toToken", {}), d, dt)
                and benchmark.has_payout(estimate))
    if endpoint != "quote":
        routes = []
        for route in payload.get("routes", []):
            steps = route.get("steps", [])
            chain_steps = [(step.get("action", {}).get("fromChainId"), step.get("action", {}).get("toChainId")) for step in steps]
            if not terms(route, route) or not steps or chain_steps[0][0] != s or chain_steps[-1][1] != d: continue
            if any(a[1] != b[0] for a, b in zip(chain_steps, chain_steps[1:])): continue
            if any(chain not in chains for step in chain_steps for chain in step): continue
            if any(route.get(k) is not None and not benchmark.same_address(chain, route[k], address)
                   for k, chain, address in (("fromAddress", s, owner), ("toAddress", d, recipient))): continue
            routes.append({"tools": [step.get("tool") for step in steps], "chains": chain_steps,
                           "toAmount": route["toAmount"], "minimum": route["toAmountMin"]})
        return {"routes": routes}
    action, estimate, tx = payload.get("action", {}), payload.get("estimate", {}), payload.get("transactionRequest") or {}
    if not action: return {"exactUnsignedQuote": False}
    family = chains[s]["chainType"]
    raw = tx.get("data")
    valid = isinstance(raw, str) and 0 < len(raw) <= 1_000_000
    try:
        if valid and family == "EVM":
            valid = (bool(bytes.fromhex(raw.removeprefix("0x"))) and tx.get("chainId") == s
                     and benchmark.same_address(s, tx.get("from"), owner)
                     and benchmark.same_address(s, tx.get("to"), chains[s]["diamondAddress"]))
        elif valid and family == "UTXO":
            valid = bytes.fromhex(raw.removeprefix("0x")).startswith(b"psbt\xff")
        elif valid and family == "STL":
            valid = int.from_bytes(base64.b64decode(raw, validate=True)[:4], "big") in (0, 2, 5)
        elif valid and family == "MVM":
            valid = bool(json.loads(raw) if raw.lstrip().startswith("{") else base64.b64decode(raw, validate=True))
    except (ValueError, TypeError, KeyError):
        valid = False
    exact = (terms(action, estimate) and estimate.get("fromAmount") == amount and valid
             and benchmark.same_address(s, action.get("fromAddress"), owner)
             and benchmark.same_address(d, action.get("toAddress"), recipient)
             and payload.get("executionType") in (None, "transaction"))
    return {"exactUnsignedQuote": bool(exact), "tool": payload.get("tool"), "actualInput": action.get("fromAmount"),
            "toAmount": estimate.get("toAmount"), "minimum": estimate.get("toAmountMin")}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--origin", default="https://li.quest")
    parser.add_argument("--accounts", type=Path, help='Local JSON mapping chain IDs to public test account addresses')
    parser.add_argument("--measurements", type=Path, default=benchmark.ROOT / "Documentation/Validation/SwapPerformance-2026-11-28/measurements.json")
    parser.add_argument("--spacing", type=float, default=1.5)
    args = parser.parse_args()
    overrides = json.loads(args.accounts.read_text()) if args.accounts else {}
    catalog = json.loads((benchmark.ROOT / "OathApp/Resources/LiFiSwapDefaults.json").read_text())
    chains = {c["id"]: c for c in catalog["chains"]}
    tokens = {(t["chainId"], t["address"]): t for group in catalog["tokens"].values() for t in group}
    tokens.update({(c["id"], c["nativeToken"]["address"]): c["nativeToken"] for c in chains.values()})
    prior = json.loads(args.measurements.read_text())["allNetworks"]["observations"]
    failed = {(r["chain"], r["kind"]) for r in prior if r["order"] == "payout" and r["outcome"] != "quoted"}
    result = {"startedUTC": datetime.now(timezone.utc).isoformat(timespec="seconds"), "order": "CHEAPEST",
              "slippage": 0.005, "accounts": "public controls" if overrides else "original benchmark", "observations": []}
    for chain, kind, case in benchmark.catalog_cases(catalog)[0]:
        if (chain, kind) not in failed: continue
        label, (s, st, sender), (d, dt, receiver), amount = case
        owner = overrides.get(str(s), sender)
        recipient = owner if s == d or (overrides and chains[s]["chainType"] == chains[d]["chainType"] == "EVM") else overrides.get(str(d), receiver)
        case = (label, (s, st, owner), (d, dt, recipient), amount)
        record = {"chain": chain, "kind": kind, "pair": label, "fromToken": st, "toChain": d, "toToken": dt, "inputAtomic": amount}
        for name in ["quote", "routes", "multiStepRoutes"]:
            if name == "multiStepRoutes" and (s == d or record["routes"].get("routes") or
                    "destinationSignatureFiltered" not in record["routes"].get("signals", [])): continue
            endpoint = "quote" if name == "quote" else "advanced/routes"
            request = benchmark.quote_request(case, endpoint, True, args.origin, allow_switch_chain=name == "multiStepRoutes")
            payload, transport = observe(request)
            record[name] = {**transport, **conditions(payload), **summarize(payload, case, chains, tokens, endpoint)}
            time.sleep(max(0, args.spacing))
        result["observations"].append(record)
        args.output.write_text(json.dumps(result, indent=2) + "\n")
        print(chain, kind, record["quote"].get("http"), record["quote"]["exactUnsignedQuote"], flush=True)
    if len(result["observations"]) != len(failed): raise ValueError("Archived pair missing from catalog")
    result["finishedUTC"] = datetime.now(timezone.utc).isoformat(timespec="seconds")
    args.output.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
