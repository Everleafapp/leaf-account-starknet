# The leaf account signature scheme

What `src/wots.cairo` verifies and `signer/src/scheme.ts` signs. All parameters are fixed.

| | |
|---|---|
| Hash | Starknet's Poseidon (Hades permutation, width 3), values are felt252 |
| Winternitz parameter | w = 16: a felt digest is 63 base-16 digits + 3 checksum digits = 66 chains of 15 steps |
| One-time signature | 66 felts |
| Tree | height h, 4 to 20 (the signer's default is 10: 960 transaction leaves and 64 message leaves) |
| Account signature | `[leaf, sig_0 .. sig_65, path_0 .. path_(h-1)]`: 67 + h felts (77 for h = 10) |
| Public key on-chain | root, public seed (below 2^176), height, epoch |

## Tweaks

Every hash takes one tweak felt that binds the account's public seed and the position of the hash:

```text
tweak = pubSeed * 2^72 + type * 2^68 + epoch * 2^44 + a * 2^20 + b * 2^8 + c

  type 0  chain step   a = leaf, b = chain (0..65), c = step (0..14)
  type 1  leaf         a = leaf
  type 2  tree node    a = node index at its height, b = height (1..h)
  epoch   the tree's number (0 at deployment, + 1 at each rotate_signer), below 2^24
```

The public seed is below 2^176, so a tweak is always below 2^248 and fits a felt without reduction.

## Hashes

```text
chain step   x' = poseidon_hash(x, tweak(0, epoch, leaf, chain, step))          one Hades permutation
leaf         poseidon_hash_span([tweak(1, epoch, leaf), pk_0, ..., pk_65])
node         poseidon_hash_span([tweak(2, epoch, j, height), left, right])
```

`poseidon_hash(x, y)` is Starknet's two-to-one hash, `hades_permutation(x, y, 2)[0]`. `poseidon_hash_span` is the
rate-2 sponge padded with 1. This is the "simple" tweakable-hash style of SPHINCS+: the chain function is a fresh
hash for every (account, tree, leaf, chain, step), which keeps multi-target attacks on many chains from adding up.

## Signing and verifying

```text
digits(d) = the 63 nibbles of d, most significant first (a felt is below 2^252),
            then the 3 base-16 digits of csum = sum(15 - digit) over those 63, most significant first
sig_i     = chain(sk_i, from 0, digits_i steps)
verify:     pk_i = chain(sig_i, from digits_i, 15 - digits_i steps); leaf = node of type 1 over pk_0..pk_65;
            hash the leaf up its authentication path; accept iff the result equals the stored root.
```

The checksum makes every forgery need some chain to run backwards, which means inverting Poseidon.

## Keys (signer only, the contract never sees them)

```text
s       = poseidon_hash_span(["everleaf/sn/v1/seed", seed[0..16], seed[16..32]])      seed: 32 random bytes
pubSeed = poseidon_hash_span(["everleaf/sn/v1/pubseed", s]) mod 2^176
leafKey = poseidon_hash_span(["everleaf/sn/v1/leaf", s, epoch, leaf])
sk_i    = poseidon_hash(leafKey, i)                                                   i = 0..65
```

Labels are Cairo short strings. The verifier does not depend on this derivation: another signer may derive keys
another way, as long as it never signs twice with one leaf.

## Leaf regions

- Transaction leaves: `0 .. 2^h - 2^h/16 - 1`. The account keeps `next_leaf` and refuses any leaf below it. A
  transaction may skip forward (the leaves it skips are burned).
- Message leaves: the top sixteenth. `is_valid_signature` (SNIP-12 messages) accepts only these, so an off-chain
  signature can never use a transaction leaf. The chain does not count message leaves: the signer's ledger must.

## Security level, honestly

- A Poseidon output is a felt (about 251 bits). Inverting a chain step or finding a second preimage takes about
  2^125 work for a quantum attacker using Grover's algorithm. Collisions do not break WOTS+ itself; they matter for
  the tree only to the extent of producing a second valid tree for the same root, which needs a collision under the
  exact tweak of that node.
- Poseidon is newer than SHA-2 and keccak and has had less study. Starknet itself relies on it (state commitment,
  class hashes), so a break of Poseidon would be a problem for far more than this account.
- The account is as safe as the chain it runs on: sequencing, proving and the L1 bridge are separate questions.
