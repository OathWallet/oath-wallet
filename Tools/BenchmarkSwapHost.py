"""Release-optimized, host-only swap benchmarks. Dependency paths are SwiftPM host build products."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlsplit, parse_qs

ROOT = Path(__file__).resolve().parents[1]


def measure(repo, output, args):
    def source(relative):
        frozen = repo / relative
        return frozen if frozen.is_file() else ROOT / relative
    def method(filename, signature):
        lines = source("OathAtmosphere/Swap/" + filename).read_text().splitlines(keepends=True)
        start = next(i for i, line in enumerate(lines) if line.startswith("    private " + signature))
        end = start if lines[start].rstrip().endswith("}") else next(i for i in range(start+1, len(lines)) if lines[i].rstrip() == "    }")
        return "".join(lines[start:end+1]).replace("    private ", "    ", 1)
    editor, picker = "OathSwapEditor.swift", "OathSwapAssetPicker.swift"
    shell = """
import Foundation
@MainActor final class SwapBenchmarkShell {
    struct PairRequest: Equatable { let wallet: String?; let pay: String; let receive: String?; let retry: Int }
    typealias Key = OathSwapAsset.WalletKey
    struct Load { let walletTokens: [Key] }
    let catalog: OathLiFiCatalog
    let networks: [OathSwapNetwork]
    var draft = OathSwapDraft()
    struct QuoteTask: Equatable { let id: OathSwapReview.ID; let attempt: Int }
    var confirming = false
    var quoteDraft: OathSwapReview?
    let quoteAttempt = 0
    var metadataRequest: PairRequest?
    var active = false
    let currentWalletID: String? = nil
    let loadAttempt = 0
    var pendingMetadata: Set<UInt64> = []
    var walletListings: [UInt64: [Key: OathSwapAsset]] = [:]
    var failed = false
    init(catalog: OathLiFiCatalog, networks: [OathSwapNetwork]) { self.catalog = catalog; self.networks = networks }
    func isCurrent(_ request: Load) -> Bool { !Task.isCancelled }
    func applyCachedPair(_ request: PairRequest) async { _ = await catalog.options(for: networks) }
"""
    shell += method(editor, "var pairRequest:") + method(editor, "var quoteTask:") + method(editor, "func refreshPair(")
    shell += method(picker, "enum WalletUpdate:") + method(picker, "func loadWallet(") + "}\n"
    starter = ROOT / "OathApp/Resources/LiFiSwapDefaults.json"
    listing = json.loads(starter.read_text())
    by_id = {str(c["id"]): c for c in listing["chains"]}
    counts = Counter()
    active, peak, stage_peak = 0, 0, 0
    stage_counts = Counter()
    lock = threading.Lock()
    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *args): pass
        def do_GET(self): self.serve()
        def do_POST(self): self.serve()
        def serve(self):
            nonlocal active, peak, stage_peak
            url = urlsplit(self.path)
            query = parse_qs(url.query)
            key = url.path.rsplit("/", 1)[-1]
            if url.path.startswith("/benchmark/"):
                with lock:
                    if key == "begin":
                        stage_counts.clear()
                        stage_peak = 0
                    data = json.dumps({"requests": dict(stage_counts), "overlap": stage_peak}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            with lock:
                counts[key] += 1
                stage_counts[key] += 1
                active += 1
                peak = max(peak, active)
                stage_peak = max(stage_peak, active)
            try:
                if key == "chains":
                    value = {"chains": listing["chains"]}
                elif key == "tokens":
                    cid = query["chains"][0]
                    time.sleep(0.12 if cid in ("1", "10") else 0.04)
                    value = {"tokens": {cid: listing["tokens"].get(cid, [])}}
                elif key == "status":
                    time.sleep(0.06)
                    value = {"status": "PENDING"}
                elif key == "routes":
                    fields = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                    left, right = str(fields["fromChainId"]), str(fields["toChainId"])
                    def token(cid, addr):
                        return next(t for t in [by_id[cid]["nativeToken"], *listing["tokens"].get(cid, [])] if t["address"] == addr)
                    value = {"routes": [{"fromChainId": int(left), "toChainId": int(right), "fromAmount": fields["fromAmount"],
                              "fromToken": token(left, fields["fromTokenAddress"]), "toToken": token(right, fields["toTokenAddress"]),
                              "toAmount": "1000000", "toAmountMin": "990000", "steps": [{"toolDetails": {"name": "Fixture"},
                              "action": {"fromChainId": int(left), "toChainId": int(right)}, "estimate": {"executionDuration": 30}}]}]}
                    time.sleep(0.06)
                else:
                    self.send_error(404)
                    return
                data = json.dumps(value).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            finally:
                with lock: active -= 1
    with tempfile.TemporaryDirectory(prefix="oath-swap-bench-") as td:
        temp = Path(td)
        wiring = temp / "Views.swift"
        wiring.write_text(shell)
        swift = ["swiftc", "-O", "-swift-version", "6"]
        for path in (args.secp, args.ed25519, args.ankr, args.diagnostics, args.database, args.browser):
            swift += ["-I", str(path)]
        swift += [str(source(p)) for p in ["OathAtmosphere/Localization/OathStringKey.swift",
                 "OathAtmosphere/Import/OathImportCatalog.swift", "OathAtmosphere/Send/OathSendAmount.swift"]]
        swift += [str(source("OathAtmosphere/Swap/" + p + ".swift")) for p in ["OathUniswapQuote", "OathThorchainSwap","OathUniswapCalldata","OathSwapProviderChoice","OathSwapPreview","OathLiFiTransaction",
                 "OathSwapMaximum","OathLiFiEVMTransaction","OathLiFiCatalog","OathSwapSelection","OathSwapCatalogStorage","OathSolanaSwap"]]
        swift += [str(wiring), str(ROOT/"Tools/BenchmarkSwap.swift"), str(args.ankr/"OathAnkr.o")]
        swift += [str(args.database/(s + ".o")) for s in ["OathSecp256k1","libsecp256k1","OathArtworkSource","OathTokenImages"]]
        swift += [str(args.ankr/"libOathAnkr.a"), str(args.diagnostics/"OathDiagnostics.o"), str(args.browser/"OathBrowser.o"),
                  "-Xlinker", "-dead_strip", "-o", str(temp/"benchmark")]
        (temp/"OathDiagnostics_OathDiagnostics.bundle").symlink_to(args.diagnostics/"OathDiagnostics_OathDiagnostics.bundle")
        subprocess.run(swift,check=True,cwd=ROOT)
        server = ThreadingHTTPServer(("127.0.0.1", 0), Provider)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            raw = subprocess.check_output([str(temp/"benchmark"), "http://127.0.0.1:" + str(server.server_port), str(starter), str(args.iterations)],cwd=ROOT)
        finally:
            server.shutdown()
            server.server_close()
        rows = json.loads(raw)
        output.write_text(json.dumps(dict(samples=rows, requests=counts, peakConcurrent=peak), indent=2)+"\n")
        print(len(rows), "observations", counts, "peak", peak)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ["source","output","ankr","database","browser","diagnostics","secp","ed25519"]:
        parser.add_argument("--"+name,type=Path,required=True)
    parser.add_argument("--iterations",type=int,default=20)
    a=parser.parse_args()
    measure(a.source.resolve(),a.output,a)
