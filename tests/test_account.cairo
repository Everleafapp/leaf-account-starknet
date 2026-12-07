use leaf_account::interface::{
    IDeclarerDispatcher, IDeclarerDispatcherTrait, IDeployableDispatcher,
    IDeployableDispatcherTrait, ILeafAccountDispatcherTrait, ILeafAccountSafeDispatcherTrait,
    ISRC5Dispatcher, ISRC5DispatcherTrait, ISRC6DispatcherTrait, ISRC6SafeDispatcher,
    ISRC6SafeDispatcherTrait, ISRC6_ID, VALIDATED,
};
use leaf_account::mocks::token::IMockTokenDispatcherTrait;
use snforge_std::{
    ContractClassTrait, start_cheat_caller_address, start_cheat_signature,
    start_cheat_transaction_hash, stop_cheat_caller_address,
};
use crate::signer::{root, sign};
use crate::utils::{
    HEIGHT, PUB_SEED, alice, first_error, guardian, leaf_acc, leaf_acc_safe, send, send_raw, setup,
    setup_with, src6, token, transfer_call,
};

#[test]
fn deploy_sets_the_signer() {
    let s = setup();
    let info = leaf_acc(@s).signer_info();
    assert_eq!(info.root, root(@s.tree));
    assert_eq!(info.pub_seed, PUB_SEED);
    assert_eq!(info.height, HEIGHT);
    assert_eq!(info.epoch, 0);
    assert_eq!(info.next_leaf, 0);
    assert_eq!(info.tx_leaves, 15);
    assert_eq!(leaf_acc(@s).leaves_left(), 15);
    assert_eq!(leaf_acc(@s).guardian(), guardian());
    assert_eq!(leaf_acc(@s).delay(), 3600);
}

#[test]
fn supports_src6_and_src5() {
    let s = setup();
    let d = ISRC5Dispatcher { contract_address: s.account };
    assert!(d.supports_interface(ISRC6_ID));
    assert!(
        d.supports_interface(0x3f918d17e5ee77373b56385708f855659a07f75997f365cf87748628532a055)
    );
    assert!(!d.supports_interface(0x1234));
}

#[test]
fn signed_transfer_executes() {
    let s = setup();
    send(s.account, @s.tree, 0, 'tx 1', array![transfer_call(s.token, alice(), 100)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 100);
    assert_eq!(token(@s).balance_of(s.account), 900);
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 1);
    assert_eq!(leaf_acc(@s).leaves_left(), 14);
}

#[test]
fn reused_leaf_is_rejected() {
    let s = setup();
    send(s.account, @s.tree, 0, 'tx 1', array![transfer_call(s.token, alice(), 1)]).unwrap();
    let r = send(s.account, @s.tree, 0, 'tx 2', array![transfer_call(s.token, alice(), 1)]);
    assert_eq!(first_error(r), 'Leaf: leaf used');
    assert_eq!(token(@s).balance_of(alice()), 1);
}

#[test]
fn replayed_signature_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 0, 'tx 1');
    send_raw(s.account, 'tx 1', sig.span(), array![transfer_call(s.token, alice(), 1)]).unwrap();
    let r = send_raw(s.account, 'tx 1', sig.span(), array![transfer_call(s.token, alice(), 1)]);
    assert_eq!(first_error(r), 'Leaf: leaf used');
}

#[test]
fn skipping_forward_burns_the_leaves_below() {
    let s = setup();
    send(s.account, @s.tree, 5, 'tx 1', array![]).unwrap();
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 6);
    assert_eq!(leaf_acc(@s).leaves_left(), 9);
    let r = send(s.account, @s.tree, 3, 'tx 2', array![]);
    assert_eq!(first_error(r), 'Leaf: leaf used');
    send(s.account, @s.tree, 6, 'tx 3', array![]).unwrap();
}

#[test]
fn signature_for_another_hash_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 0, 'other tx');
    let r = send_raw(s.account, 'tx 1', sig.span(), array![transfer_call(s.token, alice(), 1)]);
    assert_eq!(first_error(r), 'Leaf: invalid signature');
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 0);
}

#[test]
fn tampered_signature_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 0, 'tx 1').span();
    // Change one chain value, then one path node.
    for pos in array![1_u32, 40, 66, 67, 70] {
        let mut bad: Array<felt252> = array![];
        for i in 0..sig.len() {
            bad.append(if i == pos {
                *sig.at(i) + 1
            } else {
                *sig.at(i)
            });
        }
        let r = send_raw(s.account, 'tx 1', bad.span(), array![]);
        assert_eq!(first_error(r), 'Leaf: invalid signature');
    }
}

#[test]
fn wrong_leaf_in_signature_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 2, 'tx 1').span();
    let mut bad: Array<felt252> = array![3];
    for v in sig.slice(1, sig.len() - 1) {
        bad.append(*v);
    }
    let r = send_raw(s.account, 'tx 1', bad.span(), array![]);
    assert_eq!(first_error(r), 'Leaf: invalid signature');
}

#[test]
fn signature_of_the_wrong_length_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 0, 'tx 1').span();
    let r = send_raw(s.account, 'tx 1', sig.slice(0, sig.len() - 1), array![]);
    assert_eq!(first_error(r), 'Leaf: bad signature length');
    let r = send_raw(s.account, 'tx 1', array![].span(), array![]);
    assert_eq!(first_error(r), 'Leaf: bad signature length');
    // A two-felt ECDSA-style signature
    let r = send_raw(s.account, 'tx 1', array![1, 2].span(), array![]);
    assert_eq!(first_error(r), 'Leaf: bad signature length');
}

#[test]
fn leaf_index_that_is_not_a_u32_is_rejected() {
    let s = setup();
    let sig = sign(@s.tree, 0, 'tx 1').span();
    let mut bad: Array<felt252> = array![0x100000000];
    for v in sig.slice(1, sig.len() - 1) {
        bad.append(*v);
    }
    let r = send_raw(s.account, 'tx 1', bad.span(), array![]);
    assert_eq!(first_error(r), 'Leaf: bad leaf');
}

#[test]
fn message_leaf_cannot_sign_a_transaction() {
    let s = setup();
    let r = send(s.account, @s.tree, 15, 'tx 1', array![]);
    assert_eq!(first_error(r), 'Leaf: not a transaction leaf');
}

#[test]
fn last_transaction_leaf_then_none_left() {
    let s = setup();
    send(s.account, @s.tree, 14, 'tx 1', array![]).unwrap();
    assert_eq!(leaf_acc(@s).leaves_left(), 0);
    let r = send(s.account, @s.tree, 14, 'tx 2', array![]);
    assert_eq!(first_error(r), 'Leaf: leaf used');
    let r = send(s.account, @s.tree, 15, 'tx 3', array![]);
    assert_eq!(first_error(r), 'Leaf: not a transaction leaf');
}

#[test]
fn off_chain_messages_use_the_message_region() {
    let s = setup();
    let a = src6(@s);
    assert_eq!(a.is_valid_signature('hello', sign(@s.tree, 15, 'hello')), VALIDATED);
    // Wrong hash, transaction leaf, bad length: 0, never a panic.
    assert_eq!(a.is_valid_signature('hello!', sign(@s.tree, 15, 'hello')), 0);
    assert_eq!(a.is_valid_signature('hello', sign(@s.tree, 3, 'hello')), 0);
    assert_eq!(a.is_valid_signature('hello', array![1, 2]), 0);
    let mut big: Array<felt252> = array![0x100000000];
    for v in sign(@s.tree, 15, 'hello').span().slice(1, 66 + 4) {
        big.append(*v);
    }
    assert_eq!(a.is_valid_signature('hello', big), 0);
}

#[test]
fn message_signature_does_not_use_a_transaction_leaf() {
    let s = setup();
    assert_eq!(src6(@s).is_valid_signature('hello', sign(@s.tree, 15, 'hello')), VALIDATED);
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 0);
    send(s.account, @s.tree, 0, 'tx 1', array![]).unwrap();
}

#[test]
#[feature("safe_dispatcher")]
fn execute_only_from_the_protocol() {
    let s = setup();
    let a = ISRC6SafeDispatcher { contract_address: s.account };
    start_cheat_caller_address(s.account, alice());
    let r = a.__execute__(array![transfer_call(s.token, alice(), 1)]);
    assert_eq!(first_error(r), 'Leaf: invalid caller');
    stop_cheat_caller_address(s.account);
}

#[test]
fn validate_deploy_checks_and_burns_a_leaf() {
    let s = setup();
    let d = IDeployableDispatcher { contract_address: s.account };
    start_cheat_transaction_hash(s.account, 'deploy tx');
    start_cheat_signature(s.account, sign(@s.tree, 0, 'deploy tx').span());
    let v = d.__validate_deploy__(0x1, 0x2, root(@s.tree), HEIGHT, PUB_SEED, guardian(), 3600);
    assert_eq!(v, VALIDATED);
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 1);
}

#[test]
fn validate_declare_checks_and_burns_a_leaf() {
    let s = setup();
    let d = IDeclarerDispatcher { contract_address: s.account };
    start_cheat_transaction_hash(s.account, 'declare tx');
    start_cheat_signature(s.account, sign(@s.tree, 2, 'declare tx').span());
    assert_eq!(d.__validate_declare__(0x1234), VALIDATED);
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 3);
}

#[test]
#[feature("safe_dispatcher")]
fn settings_only_from_the_account() {
    let s = setup_with(0);
    let a = leaf_acc_safe(@s);
    start_cheat_caller_address(s.account, alice());
    assert_eq!(first_error_unit(a.set_guardian(alice())), 'Leaf: only the account');
    assert_eq!(first_error_unit(a.set_delay(0)), 'Leaf: only the account');
    assert_eq!(first_error_unit(a.set_limit(s.token, 1)), 'Leaf: only the account');
    assert_eq!(first_error_unit(a.remove_limit(s.token)), 'Leaf: only the account');
    assert_eq!(first_error_unit(a.rotate_signer(1, 4, 1)), 'Leaf: only the account');
    assert_eq!(first_error_unit(a.upgrade(0x1234.try_into().unwrap())), 'Leaf: only the account');
    stop_cheat_caller_address(s.account);
}

fn first_error_unit(r: starknet::SyscallResult<()>) -> felt252 {
    match r {
        Result::Ok(_) => 'no error',
        Result::Err(e) => *e.at(0),
    }
}

#[test]
fn deploy_refuses_a_zero_root_or_bad_height() {
    let c = crate::utils::account_class();
    match c.deploy(@crate::utils::ctor_args(0, guardian(), 0)) {
        Result::Ok(_) => panic!("deployed with a zero root"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: zero root'),
    }
    match c.deploy(@array![1, 3, PUB_SEED, 0, 0]) {
        Result::Ok(_) => panic!("deployed with height 3"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: bad height'),
    }
    match c.deploy(@array![1, 21, PUB_SEED, 0, 0]) {
        Result::Ok(_) => panic!("deployed with height 21"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: bad height'),
    }
    let two_176: u256 = core::num::traits::Pow::pow(2_u256, 176);
    match c.deploy(@array![1, 4, two_176.try_into().unwrap(), 0, 0]) {
        Result::Ok(_) => panic!("deployed with a 176-bit public seed"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: bad public seed'),
    }
    match c.deploy(@array![1, 4, PUB_SEED, 0, 2592001]) {
        Result::Ok(_) => panic!("deployed with a 30-day-plus delay"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: delay too long'),
    }
}
