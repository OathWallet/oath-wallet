#!/usr/bin/env python3
"""Verify production Swift request proofs with Node Ed25519, without wallet credentials."""
import sys
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
proof = (root / 'Packages/OathAnkr/Sources/OathAnkr/LiFiGateway.swift').read_text()
service = (root / 'OathAtmosphere/Swap/OathSwapPreview.swift').read_text().split('/// LI.FI chain IDs')[0]
service = service.replace('import OathAnkr', 'import CryptoKit')
test = r'''
let gateway = LiFiGateway()
var rows: [[String: Any]] = []
for (path, body) in [
    ("/v1/chains?chainTypes=EVM,SVM,UTXO,MVM,TVM,STL", ""),
    ("/v1/token?chain=9270000000000000&token=0x2%3A%3Asui%3A%3ASUI", ""),
    ("/v1/advanced/routes", #"{"fromChainId":56,"fromAmount":"10000000000000000000","options":{"integrator":"oath"}}"#),
    ("/v1/status?txHash=fixture%2Bcase", "")
] {
    var request = URLRequest(url: URL(string: OathSwapService.api.absoluteString + path)!)
    request.httpMethod = body.isEmpty ? "GET" : "POST"
    if !body.isEmpty { request.httpBody = Data(body.utf8) }
    try gateway.authorize(&request)
    precondition(request.url?.host == "oath-lifi-swap.thuglifex.workers.dev")
    precondition(request.value(forHTTPHeaderField: "x-lifi-api-key") == nil)
    rows.append(["url": request.url!.absoluteString, "body": body,
                 "method": request.httpMethod!, "headers": request.allHTTPHeaderFields!])
}
if CommandLine.arguments.contains("--live") {
    var request = URLRequest(url: LiFiGateway.origin.appendingPathComponent("v1/chains"))
    try gateway.authorize(&request)
    let (data, response) = try await URLSession.shared.data(for: request)
    precondition((response as? HTTPURLResponse)?.statusCode == 200)
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    precondition(object?["chains"] != nil)
    print("Production Swift URLSession + CryptoKit gateway request: HTTP 200")
}
try JSONSerialization.data(withJSONObject: rows).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
'''
with tempfile.TemporaryDirectory(prefix='oath-lifi-auth-') as folder:
    folder = Path(folder)
    source = folder / 'main.swift'
    source.write_text(service + '\n' + proof + '\n' + test)
    binary, fixture = folder / 'proof', folder / 'requests.json'
    subprocess.run(['xcrun', 'swiftc', str(source), '-o', str(binary)], check=True)
    subprocess.run([str(binary), str(fixture), *sys.argv[1:]], check=True)
    verifier = folder / 'verify.mjs'
    verifier.write_text(r'''
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHash, createPublicKey, verify} from 'node:crypto';
const rows = JSON.parse(readFileSync(process.argv[2], 'utf8'));
let checks = 0;
for (const row of rows) {
    const headers = Object.fromEntries(Object.entries(row.headers).map(([k,v]) => [k.toLowerCase(),v]));
    assert.equal(headers['x-lifi-api-key'], undefined);
    const url = new URL(row.url);
    const publicKey = Buffer.from(headers['x-oath-client'], 'base64');
    assert.equal(publicKey.length, 32);
    const key = createPublicKey({key:Buffer.concat([Buffer.from('302a300506032b6570032100','hex'),publicKey]),format:'der',type:'spki'});
    const digest = createHash('sha256').update(row.body).digest('hex');
    const fields = ['oath-lifi-v1',row.method,url.pathname+url.search,headers['x-oath-time'],headers['x-oath-nonce'],digest];
    const signature = Buffer.from(headers['x-oath-signature'],'base64');
    assert.equal(signature.length,64);
    assert.ok(verify(null,Buffer.from(fields.join('\n')),key,signature)); checks++;
    for (let index = 0; index < fields.length; index++) {
        const changed = [...fields]; changed[index] += 'changed';
        assert.equal(verify(null,Buffer.from(changed.join('\n')),key,signature),false); checks++;
    }
    const altered = Buffer.from(signature); altered[0] ^= 1;
    assert.equal(verify(null,Buffer.from(fields.join('\n')),key,altered),false); checks++;
}
console.log(`Passed ${checks} Swift-to-Node Ed25519 request-proof checks; no wallet material used.`);
''')
    subprocess.run(['node', str(verifier), str(fixture)], check=True)
