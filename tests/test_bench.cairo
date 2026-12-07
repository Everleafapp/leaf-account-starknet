//! Cost of one verification, for the gas notes: run `snforge test bench_` and subtract the
//! baseline's L2 gas from each verify test's L2 gas. The signatures are the TypeScript vectors
//! (height 4).

use leaf_account::wots::{LEN, root_from_path, verify};
use crate::test_vectors::{
    PUB_SEED, ROOT_E0, TX_HASH, sig_e0_leaf0_zero, sig_e0_leaf3_tx, sig_e0_leaf7_max,
};

#[test]
fn bench_baseline_load_signature() {
    let s = sig_e0_leaf3_tx().span();
    assert_eq!(s.len(), 1 + LEN + 4);
}

#[test]
fn bench_verify_tx_hash() {
    let s = sig_e0_leaf3_tx().span();
    assert!(verify(s.slice(1, LEN), TX_HASH, 3, s.slice(1 + LEN, 4), ROOT_E0, PUB_SEED, 0));
}

/// Digest 0: every message chain is walked all 15 steps, the checksum chains only 3 + 0 + 1 (the
/// most work).
#[test]
fn bench_verify_most_work() {
    let s = sig_e0_leaf0_zero().span();
    assert!(verify(s.slice(1, LEN), 0, 0, s.slice(1 + LEN, 4), ROOT_E0, PUB_SEED, 0));
}

/// Digest P - 1: mostly zero digits too, but a different leaf.
#[test]
fn bench_verify_felt_max() {
    let s = sig_e0_leaf7_max().span();
    let max: felt252 = 0x800000000000011000000000000000000000000000000000000000000000000;
    assert!(verify(s.slice(1, LEN), max, 7, s.slice(1 + LEN, 4), ROOT_E0, PUB_SEED, 0));
}

/// Four tree levels, to price one level of the authentication path.
#[test]
fn bench_four_path_levels() {
    let s = sig_e0_leaf3_tx().span();
    let r = root_from_path(0x1234, 3, s.slice(1 + LEN, 4), PUB_SEED, 0);
    assert_ne!(r, 0);
}
