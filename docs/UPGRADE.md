# Moving an exposed account to a leaf signer

A Starknet account whose signer is a STARK-curve (or secp256k1/r1) key shows that public key on-chain: in its
constructor arguments when it is deployed, and in its storage. A quantum computer that can run Shor's algorithm at
this size would turn the public key into the private key. Two ways out, both in one transaction signed by the old
key while it is still safe:

## 1. Upgrade in place (same address, nothing moves)

Most Starknet accounts can replace their own class. The account sends one multicall to itself:

```text
call 1   upgrade(LeafAccount class hash)
call 2   initialize_leaf(root, height, pub_seed, guardian, delay)
```

From call 2 on, the account runs the LeafAccount code: `initialize_leaf` sets the tree root and is accepted only
when the call comes from the account itself and no signer is set yet. If call 2 fails, the whole transaction reverts
and the old class stays. After it, the old key no longer signs anything (its two-felt signature has the wrong
length), and the tokens, NFTs, approvals and address stay as they were.

```ts
import { migrateInPlaceCalls } from "@everleaf/leaf-account-signer";
const calls = migrateInPlaceCalls(oldAccount.address, LEAF_CLASS_HASH, { root, height: 10, pubSeed, guardian, delay: 86400 });
await oldAccount.execute(calls);   // signed by the old key, one last time
```

`tests/test_upgrade.cairo` runs this with a test account that has `upgrade(class_hash)` (OpenZeppelin style).

### Real Argent and Braavos classes

Each wallet's own upgrade entry point works; the calls differ:

| Wallet class (mainnet class hash) | Calls the account sends to itself | Hook LeafAccount runs |
| --- | --- | --- |
| Argent 0.3.1 (`0x29927c8a…`) | `upgrade(LEAF_CLASS, [root, height, pub_seed, guardian, delay])` | `execute_after_upgrade(data)` |
| Argent 0.4.0 (`0x36078334…`), 0.5.0 (`0x73414441…`) | `upgrade(LEAF_CLASS, [root, height, pub_seed, guardian, delay])` | `perform_upgrade(new_implementation, data)` |
| Braavos 1.0.0 (`0x816dd029…`) | `upgrade(LEAF_CLASS)`, then `initialize_leaf(root, height, pub_seed, guardian, delay)` | none (the second call) |

Argent 0.4 and later library-call `perform_upgrade` on the new class instead of `execute_after_upgrade`; LeafAccount
implements both. Both are accepted only from the account itself.

`signer/scripts/fork-migrate.ts` runs these on a **fork of Starknet mainnet** (starknet-devnet 0.12.0
`--fork-network`): it looks for recent live accounts of each class, impersonates each one for the upgrade call
(devnet skips `__validate__` for impersonated accounts; the upgrade itself runs the wallet's real code), then stops
impersonating and sends a STRK transfer signed by the new leaf signer. On 2026-12-07 (fork head 19,150,020) all four
classes moved in place: the class became LeafAccount, the signer root matched, the leaf-signed transfer succeeded and
an old two-felt signature was refused (`runs/fork-migrate-2026-12-07.json`; no addresses recorded). This proves the
calls fit those classes; it is not a substitute for trying your own account on Sepolia first, and wallets may ship
newer classes.

- Old storage is left in place. LeafAccount's storage names all start with `leaf_`, so they do not collide with the
  old account's variables.
- The old public key stays visible in the chain's history. What changes is that it no longer controls the account.

## 2. Move everything to a new leaf account

When an account cannot change its class, deploy a leaf account and move the balances in one multicall from the old
account:

```ts
import { moveAllCalls } from "@everleaf/leaf-account-signer";
const { calls } = await moveAllCalls(provider, old.address, leafAddress, [STRK, ETH, USDC], { [STRK]: feeReserve });
await old.execute(calls);
```

`moveAllCalls` reads each balance and builds one `transfer` per token with a balance. Keep a little STRK back for
the fee of this transaction (`reserve`). NFTs, positions in other contracts and approvals given by the old account
need their own calls.

## After moving

- Revoke approvals the old account gave, if it still exists.
- Keep the seed of the leaf account offline. The tree file is public; the ledger file must never go backwards.
- Set a guardian and a delay: a delay turns a stolen seed into a race the guardian can win, instead of an instant loss.
