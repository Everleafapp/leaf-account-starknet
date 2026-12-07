# Changelog

## 0.2.0 (2026-12-07)

Beta, not audited, not deployed by us on any public network.

- **SNIP-9 v2 outside execution.** `execute_from_outside_v2` and `is_valid_outside_execution_nonce`; the interface
  id is reported by `supports_interface`. The SNIP-12 (revision 1) hash is checked with a transaction leaf, which is
  burned like any transaction's; caller, time window and nonce are checked first; delayed batches are queued as
  for the account's own transactions. Signer: `signOutsideExecution`, `outsideExecutionHash`,
  `executeFromOutsideCall`, and `LeafStarknetSigner` uses a transaction leaf for SNIP-9 typed data. Cross-vector
  test with starknet.js's hash; `npm run outside` runs it end to end on a devnet.
- **Argent 0.4+ upgrade hook.** `perform_upgrade(new_implementation, data)` (what Argent 0.4 and 0.5 library-call
  on the new class) initializes the leaf signer like `execute_after_upgrade`.
- **Real wallets on a mainnet fork.** `scripts/fork-migrate.ts` moves live Argent 0.3.1, 0.4.0, 0.5.0 and Braavos
  1.0.0 accounts to LeafAccount in place on a starknet-devnet fork of mainnet; all four worked on 2026-12-07
  (`runs/fork-migrate-2026-12-07.json`).
- **Reproducible class hash** (`npm run class-hash`, checked in CI) and a Sepolia declare/deploy script
  (`npm run sepolia`; keys from the environment, Sepolia only).
- Tests: 89 snforge, 38 node:test. Gas table re-measured.

## 0.1.0 (2026-12-07)

First public version. Beta, not audited, not deployed by us on any public network.

- `wots.cairo`: WOTS+ over Poseidon (w = 16, 66 chains, one Hades permutation per chain step), tweaked with a
  176-bit public seed and a 72-bit address; Merkle trees of height 4 to 20.
- `LeafAccount`: SNIP-6 account with an on-chain leaf counter, transaction and message leaf regions, delayed batches
  for settings and transfers above per-token limits, guardian or owner cancel, 7-day execution window, signer
  rotation, class upgrade, and in-place initialization for upgrading an existing account.
- `signer/`: Poseidon (checked against `@scure/starknet`), the scheme, key derivation, tree building on worker
  threads, a leaf ledger written before every signature, a starknet.js signer, account helpers (settings calls,
  `execute_queued`, in-place migration, move-all).
- Tests: 73 snforge tests (including cross-vectors from the TypeScript signer and verification benchmarks), 35
  node:test tests.
- Gas: measured on starknet-devnet 0.12.0, priced at mainnet gas prices of 2026-12-07 (`gas/devnet-2026-12-07.json`).
