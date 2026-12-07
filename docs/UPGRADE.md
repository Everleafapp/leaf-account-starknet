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

- Accounts with an `execute_after_upgrade(data)` hook after `upgrade` (the pattern Argent accounts use) can pass
  `[root, height, pub_seed, guardian, delay]` as that data; LeafAccount implements the hook. **This path is tested
  only with our own test account, not with a deployed Argent or Braavos class.** Read your wallet's upgrade code, and
  try it on Sepolia first.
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
