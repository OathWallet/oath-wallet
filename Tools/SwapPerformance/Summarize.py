"""Combine the two revisions' timing samples and matched live requests into a local comparison."""
from collections import Counter
import argparse
import json
import math
from pathlib import Path
from statistics import median


def stats(values):
    values = sorted(values)
    if not values:
        return None
    result = {"n": len(values), "medianMs": round(median(values), 5)}
    if len(values) >= 20:
        result["p95Ms"] = round(values[math.ceil(.95 * len(values)) - 1], 5)
    return result


def summarize_checkout(revision):
    rows = revision["lifecycle"]["checkouts"]
    result = {}
    for row in rows:
        row["routeStartToReceipt"] = sum(row[key] for key in
                                         ("routeStartToReview", "reviewToSigningReady", "authorizeToSave", "savedToReceiptState"))
    for key in ("routeStartToReview", "reviewToSigningReady", "authorizeToSave", "savedToReceiptState",
                "savedToAcknowledgement", "routeStartToReceipt"):
        # The Bitcoin journal also gets a synthetic same-chain exercise. Oath supports native BTC
        # on Bitcoin, so a BTC-to-BTC exchange is excluded from the product swap comparison.
        result[key] = {kind: stats(r[key] for r in rows if r["kind"] == kind and (kind == "bridge" or r["family"] != "bitcoin"))
                       for kind in ("swap", "bridge")}
    result["byFamily"] = {family: stats(r["authorizeToSave"] for r in rows if r["family"] == family)
                          for family in sorted({r["family"] for r in rows})}
    result["perCheckoutCalls"] = {key: [min(r["counts"].get(key, 0) for r in rows), max(r["counts"].get(key, 0) for r in rows)]
                                  for key in sorted({key for r in rows for key in r["counts"]})}
    result["maxToReview"] = {}
    for kind in ("swap", "bridge"):
        for asset in ("token", "native"):
            samples = [r for r in revision["lifecycle"]["max"] if r["kind"] == kind and r["asset"] == asset]
            result["maxToReview"][asset + " " + kind] = {
                **stats(r["candidateToReview"] for r in samples),
                "additionalExecutableQuotes": sum(r["additionalExecutableQuotes"] for r in samples),
                "fullFundingChecks": sum(r["preflight"] for r in samples),
            }
    return result


def summarize_editor(revision):
    data = revision["editor"]
    result = {}
    for stage in dict.fromkeys(r["stage"] for r in data["samples"]):
        rows = [r for r in data["samples"] if r["stage"] == stage]
        totals = Counter()
        for r in rows:
            totals.update(r["requests"])
        result[stage] = {**stats(r["ms"] for r in rows), "totalRequests": dict(totals),
                         "peakConcurrent": max(r["overlap"] for r in rows)}
        if "candidateQuotes" in rows[0]:
            result[stage]["candidateQuotes"] = sum(r["candidateQuotes"] for r in rows)
            result[stage]["candidateFeeChecks"] = sum(r["candidateFeeChecks"] for r in rows)
    return result


def compare_live(raw):
    result = []
    before, after = (raw[version]["partner"] for version in ("before", "after"))
    for pair, endpoint in dict.fromkeys((r["case"], r["endpoint"]) for r in before):
        series = [{r["round"]: r for r in rows if r["case"] == pair and r["endpoint"] == endpoint}
                  for rows in (before, after)]
        matched = sorted(i for i in set(series[0]) & set(series[1])
                         if all(by_round[i]["outcome"] == "quoted" for by_round in series))
        entry = {"pair": pair, "endpoint": endpoint, "matchedQuoteRounds": matched}
        for name, rows in zip(("before", "after"), series):
            entry[name] = {"outcomes": dict(Counter(r["outcome"] for r in rows.values())),
                           "response": stats(r["ms"] for r in rows.values()),
                           "matchedQuote": stats(rows[i]["ms"] for i in matched)}
        result.append(entry)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    def read(stem):
        return json.loads((args.input / (stem + ".json")).read_text())
    raw = {v: {"editor": read("full-editor-" + v), "lifecycle": read("lifecycle-" + v),
               "partner": read("partner-" + v), "strict": read("strict-" + v), "public": read("live-" + v + "-valid")}
           for v in ("before", "after")}
    raw["lookup"] = read("lookup")
    raw["publicReceiptVerification"] = read("chain-recheck")
    raw["allNetworks"] = read("catalog-coverage")
    summary = {v: {"editor": summarize_editor(raw[v]), "lifecycle": summarize_checkout(raw[v]),
                   "liveOutcomes": dict(Counter(r["outcome"] for r in raw[v]["partner"]))} for v in ("before", "after")}
    summary["live"] = compare_live(raw)
    summary["database"] = {key: stats(r[key] for r in raw["lookup"]) for key in raw["lookup"][0]}
    observations = raw["allNetworks"]["observations"]
    coverage = {}
    for row in observations:
        key = str(row["chain"])
        coverage.setdefault(key, {}).setdefault(row["kind"], {})[row["order"]] = row["outcome"]
    summary["allNetworks"] = coverage
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (args.output / "measurements.json").write_text(json.dumps(raw, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()
