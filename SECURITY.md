# Security

Please report vulnerabilities to **leaf@everleaf-app.xyz**. Do not open a public issue for a vulnerability.

## Status

**Beta, not audited.** The contract and the signer are tested (snforge and node:test, with cross-vectors between
the Cairo verifier and the TypeScript signer), but no third party has reviewed them. We have not deployed this class
on any public network. Do not protect value with it that you cannot afford to lose.

## What the account guarantees, and what it does not

- A transaction is accepted only with a valid WOTS+ signature from a transaction leaf at or above `next_leaf`, and
  `next_leaf` moves past it in `__validate__`, before any call runs. A leaf therefore verifies at most once on-chain,
  even when the transaction reverts later.
- **The signer must never sign twice with one leaf**, on-chain or off. Two signatures from one leaf can let anyone
  who sees both forge a signature for a third message with that leaf. The account refuses used transaction leaves,
  so such a forgery cannot spend from it; it does not count message leaves (SNIP-12), and a forged message signature
  could fool an off-chain verifier. Keep one ledger per seed, written before each signature, and never restore an
  old copy.
- Fee estimates that validate the signature use a real leaf. The signature of an estimate goes to the RPC node.
  The ledger treats it as used, so no leaf is reused; it only costs a leaf.
- **The delay protects against a stolen seed only if someone watches.** A thief with the seed can sign anything the
  owner can, including `cancel` on the owner's own queued batches. Transfers below a limit, tokens without a limit,
  and calls to other contracts run at once. A guardian who watches the `Queued` events and cancels unexpected batches
  is what turns a stolen seed into a race the owner can win (move the funds out below the limits, or rotate after
  the delay while the guardian cancels the thief's batches).
- `execute_queued` can be sent by anyone, but only with exactly the calls that were signed, only after the delay and
  only within 7 days after it.
- `initialize_leaf` and `execute_after_upgrade` only work once, from the account itself, while no signer is set.
  They exist for upgrading an existing account in one transaction; if anything in that transaction fails, the whole
  upgrade reverts.

## Post-quantum is not "unbreakable"

WOTS+ rests on the one-wayness and second-preimage resistance of the hash, here Starknet's Poseidon over a 251-bit
field. Grover's algorithm would roughly halve that security, to about 125 bits. Poseidon has been studied less than
SHA-2 or keccak; Starknet's own state commitment depends on it as well. The account also depends on Starknet itself
(sequencer, prover, L1 bridge): a quantum-resistant account does not make the chain quantum-resistant.

## Scope

In scope: `src/wots.cairo`, `src/account.cairo`, `src/interface.cairo`, and the signer under `signer/src`. The mocks in
`src/mocks/`, tests, scripts and gas tooling are not.
