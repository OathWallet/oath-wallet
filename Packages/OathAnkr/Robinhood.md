# Robinhood mainnet integration

Balance integration checked on 2026-12-16. Network ID is `robinhood`, EVM chain ID is **4663**
(`0x1237`), and the gas asset is **ETH**, with 18 decimals. This does not use
Robinhood testnet or a token named HOOD.

## Provider boundary and configuration

ANKR's `robinhood_mainnet` RPC works. Its Advanced account methods reject both
`robinhood` and `robinhood_mainnet` as unsupported blockchain arguments. RPC alone
does not provide an exhaustive owner token list or address transaction history.
Scanning the entire chain on a phone would not be a reliable substitute.

ANKR supplies the chain ID, block, native balance, ERC-20 contract reads and
transaction receipts. The app checks the canonical WETH and USDG contracts
even if an address index returns no results.

Blockscout supports paginated ERC-20 discovery, transactions, token transfers
and internal native transfers. With Alchemy configured instead, the app uses
`alchemy_getTokenBalances` for discovery and checks external transactions and
ERC-20 transfers against ANKR receipts. If both providers are configured,
Alchemy can also recover incomplete Blockscout token discovery.

When an index fails, the synchronizer supplies the Robinhood catalog for
direct ANKR reads. The client keeps usable pages within its budget. Above
10,000 indexed contracts, it limits work to listed, previously held, manually
tracked and activity-derived contracts. Coverage stays partial whenever the
index cannot finish. Unknown contracts outside these sets can still be missed.

Credentials belong only in the ignored `OathApp/Private/TokenRPC.plist`.
Use `AnkrAPIKey` and optionally `AlchemyAPIKey` or `BlockscoutAPIKey`.
The configuration helper prompts for the chosen key.

```sh
python3 Tools/ConfigureTokenRPC.py --provider alchemy
```

Rebuild after configuration. No credential is stored in the database, fixtures,
source-controlled files, or diagnostic output. Receive guidance uses manual
token tracking copy until the index is configured.

## Data flow and persistence

The client pins balances and precision to the same block and rechecks its
hash before publishing. [Swift task groups](https://developer.apple.com/documentation/swift/withthrowingtaskgroup(of:returning:isolation:body:))
limit concurrent token batches to four with up to 30 calls per batch.
A failed contract or batch leaves its last known balance intact. A successful
zero clears the previous amount. Transfer amounts never substitute for balances.

CoinGecko supplies contract mappings and token prices. The app also checks
active mainnet deployments in Robinhood's public stock-token registry, without
sending it any wallet address. The catalog is cached for a day. If CoinGecko
is unavailable on first load, the local token directory can still identify
listed tokens. Coinbase supplies ETH/USD. DEX Screener can supply a secondary
quote for a liquid, exact-contract base-token pair. Units stay visible when
a price is stale or missing.

Schema migration `v23_robinhood_ledger` adds account-scoped sync state, exact
holdings, independent history cursors, parsed events, and original response
archives. The existing asset/price/activity tables feed the home portfolio,
sorting, asset details, local-currency valuation, and transaction history.
Wallet reset removes these account records while retaining public prices and
app preferences.

History has separate external-transaction, ERC-20, and internal-transfer streams.
Each stream has a recent window with overlap and a resumable older backfill.
Page data and cursor updates commit together. Duplicate pages upsert stable
event identities. Expired index cursors can replay their window once; failed
requests never mark a stream complete. Receipt chain ID, transaction identity,
block, transfer logs, and exact native fees are checked before publication.
Pending external transactions with no block timestamp are revisited at the
head after confirmation; they are not projected as confirmed history.

With the default filter, the portfolio shows exact CoinGecko listings,
canonical WETH and USDG, active Robinhood stock tokens on chain 4663 and
explicitly tracked tokens. Matching a symbol alone never grants visibility.
Receive, EVM derivation, private-key import/export, backup metadata, and token
contract search share the existing EVM implementation. Existing full-scope EVM
wallets gain Robinhood using the same public address and derivation path;
deliberately narrow imports retain their scope. Send/sign/broadcast remains
outside this balance/history integration.

## Verification evidence

Read-only public mainnet checks on 2026-12-16 covered the following paths.

- ANKR returned balances for 60 supplied contracts across three public accounts.
- The first large fixture exceeded 10,000 indexed contracts. Without supplying
  any tracked contracts, the catalog fallback found 1,348 funded tokens,
  including all 20 expected samples. This was a partial inventory.
- Two smaller public accounts started with empty databases. Both had visible
  token balances after sync and matching offline snapshots, with and without
  the address index. One token had a fresh price. The other had stale market
  data and no qualifying alternate quote.
- The Alchemy history check validated 578 events across two public accounts.
  Blockscout access and an independent explorer comparison remain unverified.

Fixture tests cover pagination, receipt verification, exact quantities beyond
JavaScript's safe integer range, wrong networks, reorganization during a balance
snapshot, malformed responses, stale writes, partial failures, zero reconciliation,
history resumption, expired cursors, filtering, wallet isolation, and reset.
The generic iOS build and host package tests passed. No simulator or physical
device was launched.

Run read-only checks with the local configuration. Pass `--require-index`
to require Alchemy or Blockscout. To exercise direct ANKR catalog recovery for
the database test, set `OATH_ROBINHOOD_RPC_ONLY=1`.

```sh
python3 Tools/CheckRobinhoodLive.py --run --require-index
```

## Primary sources

- [Robinhood network configuration](https://docs.robinhood.com/chain/connecting/)
- [Robinhood canonical contracts](https://docs.robinhood.com/chain/contracts/)
- [Robinhood asset registry](https://docs.robinhood.com/chain/stock-token-apis/)
- [ANKR Robinhood Chain RPC](https://www.ankr.com/docs/rpc-service/chains/chains-api/robinhood/)
- [ANKR Token API](https://www.ankr.com/docs/advanced-api/token-methods/)
- [Alchemy token balances](https://www.alchemy.com/docs/data/token-api/token-api-endpoints/alchemy-get-token-balances)
- [ANKR Robinhood launch and RPC limits](https://www.ankr.com/docs/changelog/robinhood-chain/)
- [ANKR Advanced API coverage](https://www.ankr.com/docs/advanced-api/overview/)
- [Blockscout Robinhood API](https://github.com/blockscout/docs/blob/main/robinhood-api.mdx)
- [Blockscout API schema](https://github.com/blockscout/blockscout-api-v2-swagger/blob/main/swagger.yaml)
