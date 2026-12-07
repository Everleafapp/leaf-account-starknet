# Changelog

## Unreleased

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
