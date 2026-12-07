//! A test-only signer: one-time keys from a test seed, the whole tree, and signatures in the
//! account's layout [leaf, sig_0 .. sig_65, path_0 .. path_(h-1)]. The real signer (with its own
//! key derivation) is in `signer/`.

use core::poseidon::poseidon_hash_span;
use leaf_account::wots::{ADRS_CHAIN, LEN, W, chain, compress_leaf, digits, pow2, tree_node, tweak};

#[derive(Drop, Clone)]
pub struct TestTree {
    pub seed: felt252,
    pub pub_seed: felt252,
    pub epoch: u32,
    pub height: u32,
    /// levels[0] = leaves, levels[height] = [root]
    pub levels: Array<Array<felt252>>,
}

fn secret(seed: felt252, epoch: u32, leaf: u32, i: u32) -> felt252 {
    poseidon_hash_span(array![seed, epoch.into(), leaf.into(), i.into()].span())
}

pub fn leaf_pk(seed: felt252, pub_seed: felt252, epoch: u32, leaf: u32) -> felt252 {
    let mut pks: Array<felt252> = array![];
    for i in 0..LEN {
        let base = tweak(pub_seed, ADRS_CHAIN, epoch, leaf, i, 0);
        pks.append(chain(secret(seed, epoch, leaf, i), 0, W - 1, base));
    }
    compress_leaf(pks.span(), pub_seed, epoch, leaf)
}

pub fn build(seed: felt252, pub_seed: felt252, epoch: u32, height: u32) -> TestTree {
    let n = pow2(height);
    let mut leaves: Array<felt252> = array![];
    for i in 0..n {
        leaves.append(leaf_pk(seed, pub_seed, epoch, i));
    }
    let mut levels: Array<Array<felt252>> = array![leaves.clone()];
    let mut prev = leaves;
    for h in 1..height + 1 {
        let p = prev.span();
        let mut cur: Array<felt252> = array![];
        for j in 0..p.len() / 2 {
            cur.append(tree_node(*p.at(2 * j), *p.at(2 * j + 1), pub_seed, epoch, h, j));
        }
        levels.append(cur.clone());
        prev = cur;
    }
    TestTree { seed, pub_seed, epoch, height, levels }
}

pub fn root(t: @TestTree) -> felt252 {
    *t.levels.at(*t.height).at(0)
}

pub fn auth_path(t: @TestTree, leaf: u32) -> Array<felt252> {
    let mut p: Array<felt252> = array![];
    let mut idx = leaf;
    for h in 0..*t.height {
        let sib = if idx % 2 == 1 {
            idx - 1
        } else {
            idx + 1
        };
        p.append(*t.levels.at(h).at(sib));
        idx = idx / 2;
    }
    p
}

/// The 66 chain values signing `digest` with `leaf`.
pub fn wots_sign(t: @TestTree, leaf: u32, digest: felt252) -> Array<felt252> {
    let mut out: Array<felt252> = array![];
    let mut i: u32 = 0;
    for d in digits(digest) {
        let base = tweak(*t.pub_seed, ADRS_CHAIN, *t.epoch, leaf, i, 0);
        out.append(chain(secret(*t.seed, *t.epoch, leaf, i), 0, d, base));
        i += 1;
    }
    out
}

/// A full account signature: [leaf, 66 chain values, auth path].
pub fn sign(t: @TestTree, leaf: u32, digest: felt252) -> Array<felt252> {
    let mut out: Array<felt252> = array![leaf.into()];
    for v in wots_sign(t, leaf, digest) {
        out.append(v);
    }
    for v in auth_path(t, leaf) {
        out.append(v);
    }
    out
}
