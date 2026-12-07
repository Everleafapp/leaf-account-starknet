//! SNIP-9 v2 outside execution: a relayer or paymaster submits a batch the account signed.

use leaf_account::interface::{
    ILeafAccountDispatcherTrait, IOutsideHashDispatcher, IOutsideHashDispatcherTrait,
    ISRC5Dispatcher, ISRC5DispatcherTrait, ISRC9_V2Dispatcher, ISRC9_V2DispatcherTrait,
    ISRC9_V2SafeDispatcher, ISRC9_V2SafeDispatcherTrait, ISRC9_V2_ID, OutsideExecution,
    PENDING_QUEUED,
};
use leaf_account::mocks::token::IMockTokenDispatcherTrait;
use snforge_std::{
    CheatSpan, cheat_caller_address, start_cheat_block_timestamp_global,
    start_cheat_chain_id_global,
};
use starknet::ContractAddress;
use starknet::account::Call;
use crate::signer::sign;
use crate::utils::{
    DELAY, Setup, T0, alice, leaf_acc, send, setup, setup_with, stranger, token, transfer_call,
};

fn relayer() -> ContractAddress {
    'relayer'.try_into().unwrap()
}
fn any_caller() -> ContractAddress {
    'ANY_CALLER'.try_into().unwrap()
}

fn oe(caller: ContractAddress, nonce: felt252, calls: Span<Call>) -> OutsideExecution {
    OutsideExecution { caller, nonce, execute_after: T0 - 100, execute_before: T0 + 100, calls }
}

fn hash_of(s: @Setup, o: OutsideExecution) -> felt252 {
    IOutsideHashDispatcher { contract_address: *s.account }.outside_execution_hash(o)
}

fn signed(s: @Setup, leaf: u32, o: OutsideExecution) -> Array<felt252> {
    sign(s.tree, leaf, hash_of(s, o))
}

#[feature("safe_dispatcher")]
fn submit(
    s: @Setup, from: ContractAddress, o: OutsideExecution, sig: Span<felt252>,
) -> Result<Array<Span<felt252>>, Array<felt252>> {
    cheat_caller_address(*s.account, from, CheatSpan::TargetCalls(1));
    ISRC9_V2SafeDispatcher { contract_address: *s.account }.execute_from_outside_v2(o, sig)
}

fn err(r: Result<Array<Span<felt252>>, Array<felt252>>) -> felt252 {
    match r {
        Result::Ok(_) => 'no error',
        Result::Err(e) => *e.at(0),
    }
}

fn pay(s: @Setup, amount: u256) -> Span<Call> {
    array![transfer_call(*s.token, alice(), amount)].span()
}

#[test]
fn advertises_snip9_v2() {
    let s = setup();
    assert!(ISRC5Dispatcher { contract_address: s.account }.supports_interface(ISRC9_V2_ID));
}

#[test]
fn relayer_submits_a_signed_batch_and_the_leaf_is_burned() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 100));
    let sig = signed(@s, 0, o);
    submit(@s, relayer(), o, sig.span()).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 100);
    assert_eq!(leaf_acc(@s).signer_info().next_leaf, 1);
    let d = ISRC9_V2Dispatcher { contract_address: s.account };
    assert!(!d.is_valid_outside_execution_nonce('n1'));
    assert!(d.is_valid_outside_execution_nonce('n2'));
}

#[test]
fn any_caller_works_when_allowed() {
    let s = setup_with(0);
    let o = oe(any_caller(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    submit(@s, stranger(), o, sig.span()).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 5);
}

#[test]
fn wrong_caller_is_refused() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    assert_eq!(err(submit(@s, stranger(), o, sig.span())), 'Leaf: invalid outside caller');
}

#[test]
fn replayed_nonce_is_refused() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    submit(@s, relayer(), o, sig.span()).unwrap();
    assert_eq!(err(submit(@s, relayer(), o, sig.span())), 'Leaf: duplicated nonce');
    // same nonce, freshly signed with the next leaf: still refused
    let sig2 = signed(@s, 1, o);
    assert_eq!(err(submit(@s, relayer(), o, sig2.span())), 'Leaf: duplicated nonce');
    assert_eq!(token(@s).balance_of(alice()), 5);
}

#[test]
fn a_used_leaf_cannot_sign_an_outside_execution() {
    let s = setup_with(0);
    send(s.account, @s.tree, 0, 'tx 1', array![]).unwrap();
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    assert_eq!(err(submit(@s, relayer(), o, sig.span())), 'Leaf: leaf used');
}

#[test]
fn an_outside_leaf_cannot_be_reused_by_a_transaction() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    submit(@s, relayer(), o, signed(@s, 3, o).span()).unwrap();
    // leaves 0..3 are burned
    let r = send(s.account, @s.tree, 3, 'tx 1', array![]);
    assert_eq!(crate::utils::first_error(r), 'Leaf: leaf used');
    send(s.account, @s.tree, 4, 'tx 2', array![]).unwrap();
}

#[test]
fn message_leaves_cannot_sign_an_outside_execution() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 15, o); // height 4: leaf 15 is the message leaf
    assert_eq!(err(submit(@s, relayer(), o, sig.span())), 'Leaf: not a transaction leaf');
}

#[test]
fn time_window_is_enforced() {
    let s = setup_with(0);
    let early = OutsideExecution {
        caller: relayer(),
        nonce: 'n1',
        execute_after: T0,
        execute_before: T0 + 100,
        calls: pay(@s, 1),
    };
    let sig = signed(@s, 0, early);
    assert_eq!(err(submit(@s, relayer(), early, sig.span())), 'Leaf: now <= execute_after');
    let late = OutsideExecution {
        caller: relayer(), nonce: 'n2', execute_after: 0, execute_before: T0, calls: pay(@s, 1),
    };
    let sig = signed(@s, 0, late);
    assert_eq!(err(submit(@s, relayer(), late, sig.span())), 'Leaf: now >= execute_before');
    start_cheat_block_timestamp_global(T0 + 1);
    submit(@s, relayer(), early, signed(@s, 0, early).span()).unwrap();
}

#[test]
fn changed_calls_or_fields_break_the_signature() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    let more = oe(relayer(), 'n1', pay(@s, 500));
    assert_eq!(err(submit(@s, relayer(), more, sig.span())), 'Leaf: invalid signature');
    let other_nonce = oe(relayer(), 'n9', pay(@s, 5));
    assert_eq!(err(submit(@s, relayer(), other_nonce, sig.span())), 'Leaf: invalid signature');
    let later = OutsideExecution {
        caller: relayer(),
        nonce: 'n1',
        execute_after: T0 - 100,
        execute_before: T0 + 101,
        calls: pay(@s, 5),
    };
    assert_eq!(err(submit(@s, relayer(), later, sig.span())), 'Leaf: invalid signature');
}

#[test]
fn signature_is_bound_to_the_chain() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    start_cheat_chain_id_global('SN_MAIN');
    assert_eq!(err(submit(@s, relayer(), o, sig.span())), 'Leaf: invalid signature');
}

#[test]
fn wrong_length_signature_is_refused() {
    let s = setup_with(0);
    let o = oe(relayer(), 'n1', pay(@s, 5));
    let sig = signed(@s, 0, o);
    assert_eq!(
        err(submit(@s, relayer(), o, sig.span().slice(0, 10))), 'Leaf: bad signature length'
    );
}

#[test]
fn over_the_limit_or_settings_wait_for_the_delay() {
    let s = setup(); // one-hour delay
    let set = crate::utils::self_call(s.account, selector!("set_delay"), array![0]);
    let o = oe(relayer(), 'n1', array![set].span());
    let r = submit(@s, relayer(), o, signed(@s, 0, o).span()).unwrap();
    assert_eq!(r.len(), 0);
    let acc = leaf_acc(@s);
    assert_eq!(acc.pending_count(), 1);
    assert_eq!(acc.pending(0).state, PENDING_QUEUED);
    assert_eq!(acc.delay(), DELAY);
    assert_eq!(acc.signer_info().next_leaf, 1);
}
