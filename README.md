# leaf-account-starknet

A Starknet account whose signer is a Merkle tree of hash-based one-time keys (WOTS+ over Poseidon, Starknet's own
hash), with a guardian and a delay for large transfers. A TypeScript signer for starknet.js is included.

- **Hash-based signer.** Each transaction is signed by one leaf of the tree. The account stores the root and the
  lowest leaf that may still sign, and refuses any leaf below it, so a one-time key never verifies twice.
- **Guardian and delay.** With a delay set, a batch that changes the account's settings, or moves or approves more
  of a token than its limit, is queued instead of executed. Anyone can run it once the delay is over; the account
  itself or its guardian can cancel it until then.
- **Rotation.** `rotate_signer` installs the next tree (when the leaves run out, or with a new seed if the old one
  may be known). It is a setting, so it waits for the delay.
- **Upgrade in place.** An existing STARK-curve account can become a leaf account at the same address in one
  transaction; or move every balance to a new leaf account in one multicall. Tested against the real Argent 0.3.1,
  0.4.0, 0.5.0 and Braavos 1.0.0 classes on a mainnet fork. See [docs/UPGRADE.md](docs/UPGRADE.md).
- **Outside execution (SNIP-9 v2).** A relayer or paymaster can submit a batch the account signed and pay the fee;
  the account checks and burns a transaction leaf for it, like for its own transactions.

Made by [Everleaf](https://everleaf-app.xyz).

> **Beta, not audited.** Deployed on no public network by us. Read [SECURITY.md](SECURITY.md) before you put value
> in it. Hash-based signatures are believed to resist known quantum attacks; that is not the same as proven
> unbreakable.

## Why

A Starknet account usually checks a STARK-curve (or secp256k1/r1) signature, and its public key is on-chain from the
moment the account is deployed. Shor's algorithm on a large enough quantum computer would recover the private key
from it. No such machine exists today, and nobody knows when one will; what is recorded on-chain now can be attacked
then.

On 2026-12-03 StarkWare proposed a quantum-resistant design for its own Layer 1 (hash-based signatures, a withdrawal
delay and a guardian; not yet voted on as of 2026-12-07). This account brings the same ideas to Starknet accounts
today, with nothing new at the protocol level: Starknet accounts are contracts, so the signature scheme is a choice
of the account.

## Layout

```text
src/wots.cairo              WOTS+ Poseidon verifier: digits, tweaks, chains, leaves, tree, verify
src/account.cairo           LeafAccount (SNIP-6, SNIP-9 v2): validation, leaf counter, delayed batches, guardian,
                            limits, rotation, upgrade, in-place initialization, outside execution
src/interface.cairo         interfaces and ids
src/mocks/                  test-only token and classical account (not for deployment)
tests/                      snforge tests (89), TypeScript cross-vectors, verification benchmarks
signer/                     TypeScript: Poseidon, scheme, keys, trees, leaf ledger, starknet.js signer, helpers,
                            SNIP-9 outside execution; scripts/ for devnet, mainnet-fork and Sepolia runs
gas/                        measured gas runs (JSON)
runs/                       devnet and mainnet-fork test runs (JSON)
docs/                       scheme, moving an exposed account
ci/github-actions.yml       CI workflow (copy to .github/workflows to enable)
```

## Build and test

```sh
# Scarb 2.22 and Starknet Foundry 0.64 (https://github.com/software-mansion/starkup)
scarb build
snforge test                          # 89 tests

cd signer && npm ci && npm test       # 38 tests
npm run vectors                       # regenerate tests/test_vectors.cairo from the TypeScript signer
```

The Cairo tests sign with a test-only signer written in Cairo; `tests/test_vectors.cairo` checks signatures made by
the TypeScript signer, so both implementations agree on every hash.

## Use

```ts
import { Account, RpcProvider } from "starknet";
import { newSeed, buildTreeParallel, fileLedger, LeafKeys, LeafStarknetSigner, initCalldata, leafAccountAddress, settings } from "./signer/dist/index.js";

const seed = newSeed();                                  // 32 bytes: keep it offline, it is the account
const tree = await buildTreeParallel(seed, 0, 10);       // 1,024 leaves; save treeToJson(tree), it is public
const keys = new LeafKeys(seed, tree, fileLedger("ledger.json"));
const init = { root: keys.root, height: 10, pubSeed: tree.pubSeed, guardian: GUARDIAN, delay: 86400 };
const address = leafAccountAddress(LEAF_CLASS_HASH, init);
// fund `address` with STRK, then:
const account = new Account({ provider, address, signer: new LeafStarknetSigner(keys) });
await account.deployAccount({ classHash: LEAF_CLASS_HASH, constructorCalldata: initCalldata(init), addressSalt: init.root, contractAddress: address }, { skipValidate: false });
await account.execute([settings.setLimit(address, STRK, 100n * 10n ** 18n)], { skipValidate: false });   // queued for a day
```

- **Fee estimates.** starknet.js estimates fees with `skipValidate: true` by default, which leaves out the signature
  check (about 2.7 million L2 gas, see below), and the transaction then runs out of gas. Pass
  `{ skipValidate: false }`: the estimate is then signed too and uses up one leaf (the ledger skips it; the account
  allows skipping), or set `resourceBounds` yourself.
- **The ledger is the safety.** Every signature takes a new leaf and the ledger is written to disk before the
  signature is returned. Never restore an old ledger file, never sign from two machines with one seed, and call
  `ledger.syncChain(epoch, nextLeaf)` with `readSignerInfo()` if in doubt.
- **Tree build time.** Poseidon in JavaScript is slow: a height-10 tree is about 1.1 million permutations.
  `buildTreeParallel` uses worker threads: 34 seconds for height 10 on an Intel i9-9980HK (16 threads, Node 24),
  measured 2026-12-07. Signing one transaction took 31 ms on the same machine. Build once and keep the tree file.
- **Outside execution** (SNIP-9 v2). `signOutsideExecution(keys, chainId, account, { caller, nonce, executeAfter,
  executeBefore }, calls)` signs with the next transaction leaf and returns the `execute_from_outside_v2` call a
  relayer submits; `caller` may be `ANY_CALLER`. The account checks the caller, the time window and the nonce, then
  runs the calls (or queues them, under the same delay rules as its own transactions). A starknet.js
  `getOutsideTransaction` on an `Account` with `LeafStarknetSigner` works too: the signer gives SNIP-9 typed data a
  transaction leaf. `npm run outside` runs the flow on a local devnet, including replay, wrong caller, expiry and
  changed calls (`runs/devnet-outside-2026-12-07.json`).
- **Off-chain messages** (SNIP-12) are signed with the message leaves (the top sixteenth of the tree), checked by
  `is_valid_signature`. The chain does not count them; only the ledger does.

## Delays, limits and the guardian

| Call in a batch | With delay 0 | With a delay |
|---|---|---|
| Transfer, approve, transfer_from, increase_allowance of a token without a limit | runs now | runs now |
| Same, for a token with a limit, amount at or below the limit | runs now | runs now |
| Same, above the limit (or calldata that cannot be read as an amount) | runs now | whole batch queued |
| `set_guardian`, `set_delay`, `set_limit`, `remove_limit`, `rotate_signer`, `upgrade` | runs now | whole batch queued |
| `cancel`, `execute_queued` on the account itself | runs now | runs now |

A queued batch emits its calls (`Queued` event). After `delay` seconds anyone can send `execute_queued(id, calls)`
with exactly those calls; after another 7 days it expires. The account (in a signed transaction) or the guardian
(any Starknet account) can `cancel(id)` while it is queued. The delay is at most 30 days.

What the delay does not cover: calls to other contracts that move funds in other ways (for example a swap through a
router after an approval within the limit), tokens without a limit, and transfers below the limit. Limits are per
token, in its smallest unit.

## Gas

Measured on starknet-devnet 0.12.0 with `cd signer && npm run gas -- --mainnet-rpc <url> --devnet-version 0.12.0`,
then `npm run gas:table -- ../gas/devnet-2026-12-07.json`. Raw data: [gas/devnet-2026-12-07.json](gas/devnet-2026-12-07.json).
Heights 16 and 20 use sparse test trees (real keys for the first 32 leaves, stand-in siblings above), which costs
the same on-chain as a full tree. The ECDSA rows are the devnet's predeployed account (OpenZeppelin-style, one
STARK-curve key) doing the same transfers.

<!-- gas-devnet:start -->
Measured 2026-12-07 21:29 UTC on starknet-devnet (RPC 0.10.2) with `npm run gas`. Fees use Starknet mainnet gas prices from block 19150889 (L2 gas 17.30 gFRI, L1 data gas 40.61 gFRI) and STRK at $0.050775 (CoinGecko).

| Transaction | Signature (felts) | Runs | L2 gas: mean (min to max) | L1 data gas | Fee at mainnet prices (mean) |
|---|---|---|---|---|---|
| ECDSA account (devnet default): STRK transfer | 2 | 6 | 1,447,040 (1,447,040 to 1,447,040) | 192 | 0.0250 STRK ($0.0013) |
| ECDSA account (devnet default): token transfer | 2 | 1 | 1,848,080 | 320 | 0.0320 STRK ($0.0016) |
| Leaf account h=10: deploy (validate + constructor) | 77 | 1 | 6,893,280 | 544 | 0.1193 STRK ($0.0061) |
| Leaf account h=10: STRK transfer | 77 | 6 | 4,444,373 (4,351,040 to 4,511,040) | 256 | 0.0769 STRK ($0.0039) |
| Leaf account h=10: token transfer | 77 | 1 | 4,470,080 | 384 | 0.0774 STRK ($0.0039) |
| Leaf account h=10: queue a setting (set_limit) | 77 | 1 | 6,104,640 | 448 | 0.1057 STRK ($0.0054) |
| Anyone: execute_queued after the delay | 2 | 1 | 2,532,000 | 384 | 0.0438 STRK ($0.0022) |
| Leaf account h=10: queue a transfer above the limit | 77 | 1 | 5,782,640 | 448 | 0.1001 STRK ($0.0051) |
| Guardian (ECDSA account): cancel | 2 | 1 | 1,221,440 | 256 | 0.0211 STRK ($0.0011) |
| Leaf account h=16: deploy (validate + constructor) | 83 | 1 | 7,004,000 | 544 | 0.1212 STRK ($0.0062) |
| Leaf account h=16: STRK transfer | 83 | 6 | 4,581,760 (4,461,760 to 4,741,760) | 256 | 0.0793 STRK ($0.0040) |
| Leaf account h=16: token transfer | 83 | 1 | 4,540,800 | 384 | 0.0786 STRK ($0.0040) |
| Leaf account h=20: deploy (validate + constructor) | 87 | 1 | 7,104,480 | 544 | 0.1230 STRK ($0.0062) |
| Leaf account h=20: STRK transfer | 87 | 6 | 4,648,907 (4,562,240 to 4,762,240) | 256 | 0.0805 STRK ($0.0041) |
| Leaf account h=20: token transfer | 87 | 1 | 4,761,280 | 384 | 0.0824 STRK ($0.0042) |
<!-- gas-devnet:end -->

- A leaf account transfer costs about **3.0 million L2 gas more** than an ECDSA account transfer: the WOTS+ check,
  the 75 extra signature felts, and one storage write for the leaf counter.
- One verification alone (snforge, `tests/test_bench.cairo`, height 4): about 2.69 million L2 gas for a random
  digest, 4.40 million for the worst digest (all-zero digits, every message chain walked 15 steps). Each tree level
  adds about 8,600 L2 gas, so height barely matters.
- Falcon-512 accounts on Starknet exist ([S2morrow](https://github.com/feltroidprime/s2morrow), and starknet.js ships
  a `Falcon512Signer` for it). We did not measure one: its README reports about 63,000 Cairo steps for one
  verification, with a 61-felt signature and a 29-felt packed public key. A Falcon key signs many times, so it needs
  no leaf ledger; a WOTS+ leaf signs once and needs one.

## Class hash and testnet

The class hash depends only on the compiled Sierra program, so the same source, `Scarb.lock` and Scarb version give
the same hash anywhere. With Scarb 2.22.0 this version builds:

```text
LeafAccount class hash           0x5573a45cb9ab9f024fd89a4609752290ef67e8a8b2d421b57ec267cf2c78
LeafAccount compiled class hash  0x202f3bc9419a2c46780703494bc02341849ca7e8d0ba10fea210fe3204209f1
```

`scarb build && cd signer && npm run class-hash -- --check 0x5573a45cb9ab9f024fd89a4609752290ef67e8a8b2d421b57ec267cf2c78` rebuilds and compares; CI does the same.

Not deployed by us on any network: a Sepolia deploy needs test STRK from a faucet, which asks for a human check.
`npm run sepolia -- declare` declares the class from your own funded Sepolia account (keys from the environment,
refuses any chain but SN_SEPOLIA, checks the declared hash equals the local build), and
`npm run sepolia -- account --height 10` makes a seed file outside git, prints the leaf account's address, and
deploys it once that address holds test STRK.

## Credits

- WOTS+ and the tree follow the Leaf Vault scheme ([Quantum Kit](https://github.com/Everleafapp/quantum-kit),
  MIT), moved from keccak256 to Poseidon and felts.
- Tweakable hashes in the style of SPHINCS+ "simple". Starknet's Poseidon via the Cairo core library; the
  TypeScript permutation is checked against `@scure/starknet`.

## License

[MIT](LICENSE)
