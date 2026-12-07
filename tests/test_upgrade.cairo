//! An existing (exposed) account becomes a leaf account in place: same address, same balances, new
//! signer.

use leaf_account::interface::{
    ILeafAccountDispatcherTrait, ILeafInitSafeDispatcher, ILeafInitSafeDispatcherTrait,
};
use leaf_account::mocks::token::IMockTokenDispatcherTrait;
use snforge_std::signature::KeyPairTrait;
use snforge_std::signature::stark_curve::{StarkCurveKeyPairImpl, StarkCurveSignerImpl};
use snforge_std::{
    CheatSpan, ContractClassTrait, DeclareResultTrait, cheat_caller_address, declare,
    get_class_hash, start_cheat_block_timestamp_global,
};
use starknet::ContractAddress;
use starknet::account::Call;
use crate::signer::root;
use crate::utils::{
    DELAY, HEIGHT, PUB_SEED, Setup, T0, account_class, alice, first_error, guardian, leaf_acc,
    self_call, send, send_raw, setup_with, stranger, token, transfer_call, tree0,
};

const SECRET: felt252 = 0x1234567890abcdef;

/// A classical account holding 1,000 test tokens, signed by one STARK-curve key.
fn classic() -> (ContractAddress, ContractAddress) {
    start_cheat_block_timestamp_global(T0);
    let kp = KeyPairTrait::<felt252, felt252>::from_secret_key(SECRET);
    let c = declare("ClassicAccount").unwrap().contract_class();
    let (acc, _) = c.deploy(@array![kp.public_key]).unwrap();
    let tok = crate::utils::deploy_token();
    leaf_account::mocks::token::IMockTokenDispatcher { contract_address: tok }.mint(acc, 1000);
    (acc, tok)
}

fn ecdsa(hash: felt252) -> Array<felt252> {
    let kp = KeyPairTrait::<felt252, felt252>::from_secret_key(SECRET);
    let (r, s) = kp.sign(hash).unwrap();
    array![r, s]
}

fn as_setup(account: ContractAddress, tok: ContractAddress) -> Setup {
    Setup { account, tree: tree0(), token: tok, class: account_class() }
}

#[test]
fn classic_account_upgrades_and_initializes_in_one_transaction() {
    let (acc, tok) = classic();
    let leaf_class = account_class();
    let t = tree0();
    let calls = array![
        self_call(acc, selector!("upgrade"), array![leaf_class.class_hash.into()]),
        self_call(
            acc,
            selector!("initialize_leaf"),
            array![root(@t), HEIGHT.into(), PUB_SEED, guardian().into(), DELAY.into()]
        ),
    ];
    send_raw(acc, 'migrate', ecdsa('migrate').span(), calls).unwrap();

    assert_eq!(get_class_hash(acc), leaf_class.class_hash);
    let s = as_setup(acc, tok);
    let info = leaf_acc(@s).signer_info();
    assert_eq!(info.root, root(@t));
    assert_eq!(info.next_leaf, 0);
    assert_eq!(leaf_acc(@s).guardian(), guardian());
    assert_eq!(leaf_acc(@s).delay(), DELAY);
    // Same address, same balance
    assert_eq!(token(@s).balance_of(acc), 1000);

    // The old key no longer signs
    let r = send_raw(
        acc, 'old key', ecdsa('old key').span(), array![transfer_call(tok, alice(), 1)],
    );
    assert_eq!(first_error(r), 'Leaf: bad signature length');
    // The leaf tree does
    send(acc, @t, 0, 'leaf key', array![transfer_call(tok, alice(), 1)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 1);
}

#[test]
fn classic_account_upgrades_through_the_after_upgrade_hook() {
    let (acc, tok) = classic();
    let leaf_class = account_class();
    let t = tree0();
    let calls = array![
        self_call(acc, selector!("upgrade"), array![leaf_class.class_hash.into()]),
        // execute_after_upgrade(data: Array<felt252>): length-prefixed
        self_call(
            acc,
            selector!("execute_after_upgrade"),
            array![5, root(@t), HEIGHT.into(), PUB_SEED, 0, 0]
        ),
    ];
    send_raw(acc, 'migrate', ecdsa('migrate').span(), calls).unwrap();
    let s = as_setup(acc, tok);
    assert_eq!(leaf_acc(@s).signer_info().root, root(@t));
    assert_eq!(leaf_acc(@s).delay(), 0);
    send(acc, @t, 0, 'leaf key', array![transfer_call(tok, alice(), 1000)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 1000);
}

#[test]
fn argent_style_upgrade_with_data_runs_perform_upgrade() {
    // Argent 0.4 and later: upgrade(new_implementation, data) library-calls
    // perform_upgrade(new_implementation, data) on the new class.
    let (acc, tok) = classic();
    let leaf_class = account_class();
    let t = tree0();
    let calls = array![
        self_call(
            acc,
            selector!("upgrade_with_data"),
            array![leaf_class.class_hash.into(), 5, root(@t), HEIGHT.into(), PUB_SEED, 0, 0],
        ),
    ];
    send_raw(acc, 'migrate', ecdsa('migrate').span(), calls).unwrap();
    assert_eq!(get_class_hash(acc), leaf_class.class_hash);
    let s = as_setup(acc, tok);
    assert_eq!(leaf_acc(@s).signer_info().root, root(@t));
    send(acc, @t, 0, 'leaf key', array![transfer_call(tok, alice(), 1000)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 1000);
    // the old key no longer signs
    let r = send_raw(acc, 'old key', ecdsa('old key').span(), array![]);
    assert!(r.is_err());
}

#[test]
#[feature("safe_dispatcher")]
fn perform_upgrade_only_by_the_account() {
    let s = setup_with(0);
    let d = ILeafInitSafeDispatcher { contract_address: s.account };
    cheat_caller_address(s.account, stranger(), CheatSpan::TargetCalls(1));
    let r = d.perform_upgrade(s.class.class_hash, array![].span());
    assert_eq!(*r.unwrap_err().at(0), 'Leaf: only the account');
}

#[test]
fn a_failed_initialization_rolls_back_the_upgrade() {
    // Upgrading without a valid signer would leave the account unusable, so the whole batch must
    // revert.
    let (acc, _) = classic();
    let leaf_class = account_class();
    let calls = array![
        self_call(acc, selector!("upgrade"), array![leaf_class.class_hash.into()]),
        self_call(acc, selector!("initialize_leaf"), array![0, 4, PUB_SEED, 0, 0]),
    ];
    let r = send_raw(acc, 'migrate', ecdsa('migrate').span(), calls);
    assert!(r.is_err());
    assert_ne!(get_class_hash(acc), leaf_class.class_hash);
}

#[test]
#[feature("safe_dispatcher")]
fn initialization_only_once_and_only_by_the_account() {
    let s = setup_with(0);
    let init = ILeafInitSafeDispatcher { contract_address: s.account };
    cheat_caller_address(s.account, stranger(), CheatSpan::TargetCalls(1));
    match init.initialize_leaf(1, 4, 1, 0.try_into().unwrap(), 0) {
        Result::Ok(_) => panic!("stranger initialized"),
        Result::Err(e) => assert_eq!(*e.at(0), 'Leaf: only the account'),
    }
    let r = send(
        s.account,
        @s.tree,
        0,
        'again',
        array![self_call(s.account, selector!("initialize_leaf"), array![1, 4, 1, 0, 0])],
    );
    assert_eq!(first_error(r), 'Leaf: already initialized');
    let r = send(
        s.account,
        @s.tree,
        1,
        'hook',
        array![self_call(s.account, selector!("execute_after_upgrade"), array![5, 1, 4, 1, 0, 0])],
    );
    assert_eq!(first_error(r), 'Leaf: already initialized');
}

#[test]
fn leaf_account_upgrade_runs_after_the_delay() {
    let s = setup_with(DELAY);
    let class = account_class();
    let calls: Array<Call> = array![
        self_call(s.account, selector!("upgrade"), array![class.class_hash.into()])
    ];
    send(s.account, @s.tree, 0, 'upgrade', calls.clone()).unwrap();
    start_cheat_block_timestamp_global(T0 + DELAY);
    leaf_acc(@s).execute_queued(0, calls);
    assert_eq!(get_class_hash(s.account), class.class_hash);
    // State is kept across the class change.
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 1);
}
