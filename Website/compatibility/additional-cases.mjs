// Public fixtures only. No input API, accounts, network/provider calls or signing.
import assert from 'node:assert/strict';
import {readFile, writeFile, mkdir} from 'node:fs/promises';
import {createHash, createHmac, pbkdf2Sync, createPrivateKey, createPublicKey} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {createRequire} from 'node:module';
import {join} from 'node:path';
import {HDKey} from '@scure/bip32';
import {base58, bech32} from '@scure/base';
import RabbyModule from '@rabby-wallet/eth-hd-keyring';

const sha=data=>createHash('sha256').update(data).digest('hex');
const require=createRequire(import.meta.url);
const RabbyKeyring=RabbyModule.default;
const run=(command,args,options={})=>execFileSync(command,args,{encoding:'utf8',timeout:900000,maxBuffer:16*1024*1024,...options});

// SLIP-0010 Ed25519: hardened private derivation, with Node/OpenSSL public keys.
// Kept independent of Wallet Core. The published SLIP-0010 public vector below
// checks this reference implementation before its addresses are used.
function solanaPublic(seed,path) {
 assert.match(path,/^m(?:\/[0-9]+')+$/);
 let pair=createHmac('sha512','ed25519 seed').update(seed).digest();
 for(const part of path.split('/').slice(1)) {
  const index=Number(part.slice(0,-1)); assert.ok(Number.isInteger(index)&&index>=0&&index<0x80000000);
  const serialized=Buffer.alloc(4);serialized.writeUInt32BE(index+0x80000000);
  const next=createHmac('sha512',pair.subarray(32)).update(Buffer.concat([Buffer.from([0]),pair.subarray(0,32),serialized])).digest();
  pair.fill(0);pair=next;
 }
 const der=Buffer.concat([Buffer.from('302e020100300506032b657004220420','hex'),pair.subarray(0,32)]);
 try{return createPublicKey(createPrivateKey({key:der,format:'der',type:'pkcs8'})).export({format:'der',type:'spki'}).subarray(-32);}
 finally {pair.fill(0);der.fill(0);}
}

export async function additionalCases(source,output,packageDir) {
 const startedAt=new Date().toISOString(),checks=[];
 for(const [name,version] of [['@rabby-wallet/eth-hd-keyring','4.3.7'],['@scure/bip32','1.3.3'],['@scure/base','1.1.9']]){
  const pkg=JSON.parse(await readFile(new URL(`node_modules/${name}/package.json`,import.meta.url),'utf8'));
  assert.equal(pkg.name,name);assert.equal(pkg.version,version);
 }
 const record=(id,label,kind,details={})=>checks.push({id,label,kind,status:'passed',...details});
 const fixtureFile=await readFile(join(source,'LocalizationTests/OathWalletEngineTests.swift'),'utf8');
 const phrase=fixtureFile.match(/private let fixture = "([^"]+)"/)[1];
 const {HDWallet,CoinType,CoinTypeExt}=await require(packageDir).initWasm();
 const walletAddress=(wallet,coin,path)=>{const key=wallet.getKey(coin,path);try{return CoinTypeExt.deriveAddress(coin,key);}finally{key.delete();}};

 for(const [passphrase,group] of [['','ordinary'],['TREZOR','public-passphrase']]) {
  const keyring=new RabbyKeyring();
  await keyring.deserialize({mnemonic:phrase,passphrase});
  const accounts=await keyring.activeAccounts([0,1,5]);
  const wallet=HDWallet.createWithMnemonic(phrase,passphrase);
  try {
   assert.equal(accounts.length,3);
   for(const [position,index] of [0,1,5].entries()) {
    const path=`m/44'/60'/0'/0/${index}`;
    assert.equal(keyring.getPathForIndex(index),path);
    const address=walletAddress(wallet,CoinType.ethereum,path).toLowerCase();
    assert.equal(accounts[position].toLowerCase(),address);
    record(`rabby-${group}-${index}`,`Rabby keyring: ${group}, account ${index}`,'library-vector',{path,address});
   }
  } finally {wallet.delete();}
 }

 const solanaFile=await readFile(join(source,'Packages/OathDatabase/Sources/OathDatabase/SolanaReceive.swift'),'utf8');
 const enumSource=solanaFile.slice(solanaFile.indexOf('public enum SolanaDerivation:'),solanaFile.indexOf('\npublic struct SolanaReceiveAddress:')).trim();
 assert.ok(enumSource.endsWith('}'));
 const swiftFile=join(output,'solana-paths.swift');
 // Execute the unchanged released enum; the harness replaces only the error
 // type owned by its database package. No database or importer is executed.
 await writeFile(swiftFile,`import Foundation\nenum StoreError: Error { case invalidValue(String) }\n${enumSource}\n`+String.raw`
var results: [[String: Any]] = []
for convention in SolanaDerivation.allCases {
 for index in [0, 1, 5] {
  let path = try convention.path(accountIndex: index)
  precondition(SolanaDerivation.accountIndex(in: path) == index)
  precondition(SolanaDerivation.matching(path: path) == convention)
  results.append(["convention": convention.rawValue, "index": index, "path": path])
 }
 for index in [-1, 2_147_483_648] {
  do { _ = try convention.path(accountIndex: index); fatalError("Out-of-range index accepted") }
  catch StoreError.invalidValue { }
 }
 _ = try convention.path(accountIndex: 2_147_483_647)
}
for path in ["m/501'/0'/0/0", "m/44'/501'/0/0", "m/44'/501'/01'", "m/44'/501'/2147483648'", "m/44'/501'/0'/1'"] {
 precondition(SolanaDerivation.accountIndex(in: path) == nil)
 precondition(SolanaDerivation.matching(path: path) == nil)
}
print(String(data: try JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]), encoding: .utf8)!)
`);
 const paths=JSON.parse(run('swift',[swiftFile]));assert.equal(paths.length,6);
 record('solana-released-path-enum','Released Solana path formatter: six paths, index bounds and nonmatching paths','source-execution',{sourceSHA256:sha(enumSource),scope:'Isolated unchanged SolanaDerivation enum with a harness error type; not the database, importer or activity discovery.'});
 // SLIP-0010 test vector 1, chain m/0H; compare only its public key.
 assert.equal(solanaPublic(Buffer.from('000102030405060708090a0b0c0d0e0f','hex'),"m/0'").toString('hex'),'8c8a13df77a28f3445213a0f432fde644acaa215fc72dcdf300d5efaa85d350c');
 const seed=pbkdf2Sync(phrase.normalize('NFKD'),'mnemonic',2048,64,'sha512');
 const wallet=HDWallet.createWithMnemonic(phrase,'');
 try {
  const distinct=new Set();
  for(const {convention,index,path} of paths) {
   const expected=`m/44'/501'/${index}'`+(convention==='phantom'?"/0'":'');assert.equal(path,expected);
   const address=base58.encode(solanaPublic(seed,path));
   assert.equal(walletAddress(wallet,CoinType.solana,path),address);assert.ok(!distinct.has(address));distinct.add(address);
   record(`phantom-${convention.toLowerCase()}-${index}`,`Phantom documented ${convention==='phantom'?'bip44Change':'bip44'}: account ${index}`,'library-vector',{path,address});
  }
 } finally {wallet.delete();}

 // Compile a separate Mac executable against the unchanged released package.
 // Only the fixed public test seed is sent through stdin, never process args.
 const harness=join(output,'bitcoin-harness');await mkdir(join(harness,'Sources','CaseRunner'),{recursive:true});
 await writeFile(join(harness,'Package.swift'),`// swift-tools-version: 6.1\nimport PackageDescription\nlet package = Package(name: "CaseRunner", platforms: [.macOS("15.5")], dependencies: [.package(path: ${JSON.stringify(join(source,'Packages/OathBitcoin'))})], targets: [.executableTarget(name: "CaseRunner", dependencies: [.product(name: "OathBitcoin", package: "OathBitcoin")])])\n`);
 await writeFile(join(harness,'Sources','CaseRunner','main.swift'),String.raw`import Foundation
import OathBitcoin
let seed = FileHandle.standardInput.readDataToEndOfFile()
precondition(seed.count == 64)
var rows: [[String: Any]] = []
for account: UInt32 in [0, 1] {
 let wallet = try BitcoinKeys.wallet(seed: seed, account: account)
 for branch in wallet.branches where branch.type == .nativeSegwit {
  for address in try BitcoinKeys.addresses(branch: branch, range: 0..<2) {
   rows.append(["account": account, "change": branch.change, "index": address.index, "address": address.address])
  }
 }
}
print(String(data: try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]), encoding: .utf8)!)
`);
 run('swift',['build','--package-path',harness,'--scratch-path',join(output,'additional-host-build'),'--jobs','4'],{stdio:['ignore','pipe','pipe']});
 const binPath=run('swift',['build','--package-path',harness,'--scratch-path',join(output,'additional-host-build'),'--show-bin-path']).trim();
 const bitcoinRows=JSON.parse(run(join(binPath,'CaseRunner'),[],{input:seed}));assert.equal(bitcoinRows.length,8);
 const hd=HDKey.fromMasterSeed(seed);
 try {
  const identities=new Set();
  for(const row of bitcoinRows) {
   assert.ok([0,1].includes(row.account)&&[0,1].includes(row.change)&&[0,1].includes(row.index));
   const path=`m/84'/0'/${row.account}'/${row.change}/${row.index}`;
   assert.ok(!identities.has(path));identities.add(path);
   const key=hd.derive(path);
   const keyHash=createHash('ripemd160').update(createHash('sha256').update(key.publicKey).digest()).digest();
   const address=bech32.encode('bc',[0,...bech32.toWords(keyHash)]);key.wipePrivateData();
   assert.equal(row.address,address);
   record(`sparrow-bip84-${row.account}-${row.change}-${row.index}`,`Single-signature BIP84: account ${row.account}, ${row.change?'change':'receive'} ${row.index}`,'core-vector',{path,address});
  }
  for(const [path,address] of [["m/84'/0'/0'/0/0",'bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu'],["m/84'/0'/0'/0/1",'bc1qnjg0jd8228aq7egyzacy8cys3knf9xvrerkf9g'],["m/84'/0'/0'/1/0",'bc1q8c6fshw2dlwun7ekn9qwf37cu2rn755upcp6el']])assert.equal(checks.find(c=>c.path===path)?.address,address);
 } finally {seed.fill(0);hd.wipePrivateData();}
 assert.equal(checks.length,21);
 const tooling=[];
 for(const path of ['additional-cases.mjs','package-lock.json'])tooling.push({path:'Website/compatibility/'+path,sha256:sha(await readFile(new URL(path,import.meta.url)))});
 return {startedAt,completedAt:new Date().toISOString(),checks,tooling,versions:{rabbyRelease:'0.94.18',rabbySourceCommit:'449bbbca69e34ed9508d13aacbf817ac22bdf254',rabbyKeyring:'4.3.7',scureBip32:'1.3.3',scureBase:'1.1.9',sparrowRelease:'2.5.7',sparrowSourceCommit:'8cdfab3e4fc94fa4f3945c708f088607e6c70dd6',phantomDocumentationReviewed:'2026-12-02'},scope:'Rabby keyring versus Wallet Core; independent SLIP-0010 versus Wallet Core using the released Solana path formatter; compiled released OathBitcoin versus independent BIP32/BIP84. Sparrow policy source was reviewed, but Sparrow itself was not executed. No installed-app, account-discovery, signing or funded-transfer testing.'};
}
