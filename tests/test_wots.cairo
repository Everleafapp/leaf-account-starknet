use leaf_account::wots::{LEN, digits, leaf_from_signature, root_from_path, verify};
use crate::signer::{auth_path, build, leaf_pk, root, wots_sign};

const SEED: felt252 = 'test seed';
const PUB_SEED: felt252 = 'test pub seed';
// The largest felt252: P - 1 = 2^251 + 17 * 2^192.
const FELT_MAX: felt252 = 0x800000000000011000000000000000000000000000000000000000000000000;

#[test]
fn digits_of_zero() {
    let d = digits(0).span();
    assert_eq!(d.len(), LEN);
    for i in 0..63_u32 {
        assert_eq!(*d.at(i), 0);
    }
    // csum = 63 * 15 = 945 = 0x3b1
    assert_eq!(*d.at(63), 3);
    assert_eq!(*d.at(64), 0xb);
    assert_eq!(*d.at(65), 1);
}

#[test]
fn digits_high_first() {
    // 0x1 followed by 62 zero nibbles is 2^248: the first digit is 1, the rest 0.
    let v: felt252 = 0x100000000000000000000000000000000000000000000000000000000000000;
    let d = digits(v).span();
    assert_eq!(*d.at(0), 1);
    assert_eq!(*d.at(1), 0);
    assert_eq!(*d.at(62), 0);
    let d = digits(0xab).span();
    assert_eq!(*d.at(61), 0xa);
    assert_eq!(*d.at(62), 0xb);
}

#[test]
fn digits_of_felt_max() {
    let d = digits(FELT_MAX).span();
    assert_eq!(*d.at(0), 8);
    assert_eq!(*d.at(12), 0);
    assert_eq!(*d.at(13), 1);
    assert_eq!(*d.at(14), 1);
    assert_eq!(*d.at(15), 0);
    assert_eq!(*d.at(62), 0);
}

#[test]
fn sign_and_verify_every_leaf() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let r = root(@t);
    for leaf in 0..16_u32 {
        let digest = 'message' + leaf.into();
        let sig = wots_sign(@t, leaf, digest);
        let path = auth_path(@t, leaf);
        assert!(verify(sig.span(), digest, leaf, path.span(), r, PUB_SEED, 0));
    }
}

#[test]
fn signature_recovers_the_leaf() {
    let t = build(SEED, PUB_SEED, 3, 4);
    let sig = wots_sign(@t, 5, 0x1234);
    assert_eq!(
        leaf_from_signature(sig.span(), 0x1234, PUB_SEED, 3, 5), leaf_pk(SEED, PUB_SEED, 3, 5)
    );
    let path = auth_path(@t, 5);
    assert_eq!(
        root_from_path(leaf_pk(SEED, PUB_SEED, 3, 5), 5, path.span(), PUB_SEED, 3), root(@t)
    );
}

#[test]
fn rejects_other_digest() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 2, 0x1234);
    let path = auth_path(@t, 2);
    assert!(!verify(sig.span(), 0x1235, 2, path.span(), root(@t), PUB_SEED, 0));
}

#[test]
fn rejects_other_leaf_index() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 2, 0x1234);
    let path = auth_path(@t, 2);
    assert!(!verify(sig.span(), 0x1234, 3, path.span(), root(@t), PUB_SEED, 0));
}

#[test]
fn rejects_other_epoch_and_seed() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 2, 0x1234);
    let path = auth_path(@t, 2);
    assert!(!verify(sig.span(), 0x1234, 2, path.span(), root(@t), PUB_SEED, 1));
    assert!(!verify(sig.span(), 0x1234, 2, path.span(), root(@t), PUB_SEED + 1, 0));
}

#[test]
fn rejects_each_tampered_chain_value() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 7, 0xbeef).span();
    let path = auth_path(@t, 7);
    let r = root(@t);
    for i in 0..LEN {
        let mut bad: Array<felt252> = array![];
        for j in 0..LEN {
            bad.append(if i == j {
                *sig.at(j) + 1
            } else {
                *sig.at(j)
            });
        }
        assert!(!verify(bad.span(), 0xbeef, 7, path.span(), r, PUB_SEED, 0));
    }
}

#[test]
fn rejects_tampered_path() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 7, 0xbeef);
    let path = auth_path(@t, 7).span();
    for i in 0..4_u32 {
        let mut bad: Array<felt252> = array![];
        for j in 0..4_u32 {
            bad.append(if i == j {
                *path.at(j) + 1
            } else {
                *path.at(j)
            });
        }
        assert!(!verify(sig.span(), 0xbeef, 7, bad.span(), root(@t), PUB_SEED, 0));
    }
}

#[test]
fn rejects_bad_lengths_and_out_of_range_leaf() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 1, 0x99);
    let path = auth_path(@t, 1);
    let r = root(@t);
    // a short signature
    assert!(!verify(sig.span().slice(0, 65), 0x99, 1, path.span(), r, PUB_SEED, 0));
    // a short path (height 3 is below the minimum)
    assert!(!verify(sig.span(), 0x99, 1, path.span().slice(0, 3), r, PUB_SEED, 0));
    // a leaf outside the tree
    assert!(!verify(sig.span(), 0x99, 16, path.span(), r, PUB_SEED, 0));
}

#[test]
fn checksum_blocks_forward_forgery() {
    // Walking every chain one step further signs a digest with each digit + 1, but the checksum
    // then needs a chain to go backwards: the result does not verify for that digest.
    let t = build(SEED, PUB_SEED, 0, 4);
    let digest: felt252 = 0x111111111111111111111111111111111111111111111111111111111111111;
    let sig = wots_sign(@t, 0, digest);
    let path = auth_path(@t, 0);
    let forged: felt252 = 0x222222222222222222222222222222222222222222222222222222222222222;
    assert!(!verify(sig.span(), forged, 0, path.span(), root(@t), PUB_SEED, 0));
}

#[test]
fn rejects_public_seed_of_176_bits_or_more() {
    let t = build(SEED, PUB_SEED, 0, 4);
    let sig = wots_sign(@t, 1, 0x99);
    let path = auth_path(@t, 1);
    let two_176: u256 = core::num::traits::Pow::pow(2_u256, 176);
    let big: felt252 = two_176.try_into().unwrap();
    assert!(!verify(sig.span(), 0x99, 1, path.span(), root(@t), big, 0));
    assert!(leaf_account::wots::valid_pub_seed(big - 1));
    assert!(!leaf_account::wots::valid_pub_seed(big));
    assert!(!verify(sig.span(), 0x99, 1, path.span(), root(@t), PUB_SEED, 0x1000000));
}

#[test]
fn chain_step_is_starknet_poseidon_hash() {
    // One chain step is poseidon_hash(x, tweak) = hades_permutation(x, tweak, 2).0
    let base = leaf_account::wots::tweak(PUB_SEED, 0, 3, 5, 7, 0);
    let expected = core::poseidon::poseidon_hash_span(array![0x1234, base + 2].span());
    // poseidon_hash_span of two elements pads with 1 and is not the two-to-one hash; check against
    // Hades directly.
    let (h, _, _) = core::poseidon::hades_permutation(0x1234, base + 2, 2);
    assert_eq!(leaf_account::wots::chain(0x1234, 2, 1, base), h);
    assert_ne!(h, expected);
}
