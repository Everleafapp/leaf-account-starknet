//! Leaf WOTS+ over Poseidon: hash-based one-time signatures and the Merkle tree of one-time keys that a leaf
//! account stores as its signer. Only the verifier lives on-chain; keys and signing are off-chain (see `signer/`).
//!
//! Parameters (fixed): Starknet's Poseidon hash, felt252 values, w = 16. A felt252 digest (a transaction hash) is
//! signed as 63 base-16 digits, high digit first, plus 3 checksum digits: 66 hash chains of 15 steps.
//!
//! Every hash is tweaked with the account's public seed and a one-felt address:
//!
//!   adrs = type * 2^128 + epoch * 2^96 + a * 2^64 + b * 2^32 + c
//!     type 0  chain step   a = leaf, b = chain (0..65), c = step (0..14)
//!     type 1  leaf         a = leaf                       data = the 66 chain ends
//!     type 2  tree node    a = node index at its height, b = height (1..h)
//!
//!   H(pubSeed, adrs, data...) = poseidon_hash_span([pubSeed, adrs, data...])

use core::hash::HashStateTrait;
use core::poseidon::PoseidonTrait;

/// Winternitz parameter: digits are base 16, chains have 15 steps.
pub const W: u32 = 16;
/// Message digits: a felt252 is below 2^252, so 63 nibbles hold it.
pub const LEN1: u32 = 63;
/// Checksum digits: the checksum is at most 63 * 15 = 945 < 16^3.
pub const LEN2: u32 = 3;
/// Chains per one-time key.
pub const LEN: u32 = 66;
/// Smallest and largest tree heights an account accepts.
pub const MIN_HEIGHT: u32 = 4;
pub const MAX_HEIGHT: u32 = 20;

pub const ADRS_CHAIN: felt252 = 0;
pub const ADRS_LEAF: felt252 = 1;
pub const ADRS_NODE: felt252 = 2;

const SHIFT_32: felt252 = 0x100000000;
const SHIFT_64: felt252 = 0x10000000000000000;
const SHIFT_96: felt252 = 0x1000000000000000000000000;
const SHIFT_128: felt252 = 0x100000000000000000000000000000000;

/// The address felt of one hash call.
pub fn adrs(t: felt252, epoch: u32, a: u32, b: u32, c: u32) -> felt252 {
    t * SHIFT_128 + epoch.into() * SHIFT_96 + a.into() * SHIFT_64 + b.into() * SHIFT_32 + c.into()
}

/// The 66 digits a digest is signed as: 63 message digits, most significant first, then the 3 digits of
/// csum = sum(15 - digit), most significant first.
pub fn digits(digest: felt252) -> Array<u32> {
    let v: u256 = digest.into();
    // Little-endian nibbles: 32 from the low half, 31 from the high half (a felt has at most 252 bits).
    let mut le: Array<u32> = array![];
    let mut lo = v.low;
    for _ in 0..32_u32 {
        let (q, r) = DivRem::div_rem(lo, 16_u128.try_into().unwrap());
        le.append(r.try_into().unwrap());
        lo = q;
    }
    let mut hi = v.high;
    for _ in 0..31_u32 {
        let (q, r) = DivRem::div_rem(hi, 16_u128.try_into().unwrap());
        le.append(r.try_into().unwrap());
        hi = q;
    }
    let le = le.span();
    let mut out: Array<u32> = array![];
    let mut csum: u32 = 0;
    let mut i: u32 = LEN1;
    while i != 0 {
        i -= 1;
        let d = *le.at(i);
        out.append(d);
        csum += W - 1 - d;
    }
    out.append(csum / 256);
    out.append((csum / 16) % 16);
    out.append(csum % 16);
    out
}

/// Walk one chain from step `start` for `steps` steps. `base` is adrs(ADRS_CHAIN, epoch, leaf, chain, 0).
pub fn chain(x: felt252, start: u32, steps: u32, pub_seed: felt252, base: felt252) -> felt252 {
    let mut v = x;
    let mut s = start;
    let end = start + steps;
    while s != end {
        v = PoseidonTrait::new().update(pub_seed).update(base + s.into()).update(v).finalize();
        s += 1;
    }
    v
}

/// Compress the 66 chain ends of a one-time key into its leaf.
pub fn compress_leaf(pks: Span<felt252>, pub_seed: felt252, epoch: u32, leaf: u32) -> felt252 {
    let mut st = PoseidonTrait::new().update(pub_seed).update(adrs(ADRS_LEAF, epoch, leaf, 0, 0));
    for pk in pks {
        st = st.update(*pk);
    }
    st.finalize()
}

/// One tree node from its two children. `height` is the node's height (1..h), `index` its index at that height.
pub fn tree_node(left: felt252, right: felt252, pub_seed: felt252, epoch: u32, height: u32, index: u32) -> felt252 {
    PoseidonTrait::new()
        .update(pub_seed)
        .update(adrs(ADRS_NODE, epoch, index, height, 0))
        .update(left)
        .update(right)
        .finalize()
}

/// The leaf a signature recovers for `digest`. Equals the signer's leaf only for a valid signature; a wrong
/// signature yields another value, it never panics. `sig` must hold LEN values (checked by the caller).
pub fn leaf_from_signature(sig: Span<felt252>, digest: felt252, pub_seed: felt252, epoch: u32, leaf: u32) -> felt252 {
    let ds = digits(digest);
    let mut st = PoseidonTrait::new().update(pub_seed).update(adrs(ADRS_LEAF, epoch, leaf, 0, 0));
    let mut i: u32 = 0;
    for d in ds {
        let base = adrs(ADRS_CHAIN, epoch, leaf, i, 0);
        st = st.update(chain(*sig.at(i), d, W - 1 - d, pub_seed, base));
        i += 1;
    }
    st.finalize()
}

/// Hash a leaf up its authentication path (bottom sibling first) to the root.
pub fn root_from_path(leaf_hash: felt252, leaf: u32, path: Span<felt252>, pub_seed: felt252, epoch: u32) -> felt252 {
    let mut x = leaf_hash;
    let mut idx = leaf;
    let mut h: u32 = 0;
    for sib in path {
        let up = idx / 2;
        x =
            if idx % 2 == 1 {
                tree_node(*sib, x, pub_seed, epoch, h + 1, up)
            } else {
                tree_node(x, *sib, pub_seed, epoch, h + 1, up)
            };
        idx = up;
        h += 1;
    }
    x
}

/// True if `sig` (LEN chain values) and `path` sign `digest` with `leaf` of the tree with this root. Returns false
/// for wrong lengths, a leaf outside the tree, or a wrong signature; never panics on bad input.
pub fn verify(
    sig: Span<felt252>,
    digest: felt252,
    leaf: u32,
    path: Span<felt252>,
    root: felt252,
    pub_seed: felt252,
    epoch: u32,
) -> bool {
    if sig.len() != LEN {
        return false;
    }
    let height = path.len();
    if height < MIN_HEIGHT || height > MAX_HEIGHT {
        return false;
    }
    if leaf >= pow2(height) {
        return false;
    }
    let lf = leaf_from_signature(sig, digest, pub_seed, epoch, leaf);
    root_from_path(lf, leaf, path, pub_seed, epoch) == root
}

pub fn pow2(n: u32) -> u32 {
    let mut r: u32 = 1;
    for _ in 0..n {
        r *= 2;
    }
    r
}
