#!/usr/bin/env python3
"""Run production Robinhood client/database checks against public accounts.

Read-only mainnet requests. Never derives keys, signs, broadcasts, launches an
app, or uses a simulator/device. Credentials are loaded locally by Swift tests.
"""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = ROOT / "Packages/OathAnkr/Tests/OathAnkrTests/Fixtures/robinhood-public-accounts.json"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", action="store_true", help="Perform live public-network reads")
    parser.add_argument("--require-index", action="store_true", help="Require Blockscout or Alchemy address discovery")
    parser.add_argument("--config", type=Path, default=ROOT / "OathApp/Private/TokenRPC.plist")
    parser.add_argument("--scratch-root", type=Path, default=Path("/tmp/oath-robinhood-live-check"))
    args = parser.parse_args()
    if not args.run:
        parser.print_help()
        return 0
    try:
        values = plistlib.loads(args.config.read_bytes())
        if not values.get("AnkrAPIKey"):
            raise ValueError()
        indexed = bool(values.get("BlockscoutAPIKey") or values.get("AlchemyAPIKey"))
    except Exception:
        print("Missing or unreadable local RPC configuration; no credential printed.", file=sys.stderr)
        return 2
    if args.require_index and not indexed:
        print("Configure Blockscout or Alchemy for indexed discovery and history checks.", file=sys.stderr)
        return 2
    env = dict(os.environ, OATH_ROBINHOOD_LIVE="1", OATH_ANKR_CONFIG=str(args.config.resolve()),
               OATH_ROBINHOOD_SAMPLES=str(SAMPLES))
    runs = [
        ("OathAnkr", "RobinhoodTests.testLive"),
        ("OathDatabase", "RobinhoodLedgerTests.testLiveProductionSyncAndOfflineCache"),
    ]
    for package, selection in runs:
        result = subprocess.run(["swift", "test", "--package-path", str(ROOT / "Packages" / package),
                                 "--scratch-path", str(args.scratch_root / package), "--build-system", "native",
                                 "--filter", selection], cwd=ROOT, env=env)
        if result.returncode:
            return result.returncode
    print("Public balance, cold token discovery, price, and offline database checks passed.")
    if indexed:
        print("Checked configured history streams against ANKR receipts.")
    else:
        print("PARTIAL COVERAGE: RPC catalog fallback only. No address index or history checks.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
