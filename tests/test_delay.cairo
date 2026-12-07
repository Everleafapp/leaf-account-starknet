use leaf_account::interface::{
    ILeafAccountDispatcherTrait, ILeafAccountSafeDispatcherTrait, PENDING_CANCELLED,
    PENDING_EXECUTED, PENDING_QUEUED,
};
use leaf_account::mocks::token::IMockTokenDispatcherTrait;
use snforge_std::{
    CheatSpan, EventSpyAssertionsTrait, cheat_caller_address, spy_events,
    start_cheat_block_timestamp_global, start_cheat_caller_address, stop_cheat_caller_address,
};
use starknet::account::Call;
use starknet::{ContractAddress, SyscallResult};
use crate::signer::{build, root};
use crate::utils::{
    DELAY, PUB_SEED, SEED, Setup, T0, alice, approve_call, first_error, guardian, leaf_acc,
    leaf_acc_safe, self_call, send, setup, setup_with, stranger, token, transfer_call,
};

fn set_limit_call(account: ContractAddress, token: ContractAddress, amount: u256) -> Call {
    let mut cd: Array<felt252> = array![token.into()];
    amount.serialize(ref cd);
    self_call(account, selector!("set_limit"), cd)
}

fn unit_error(r: SyscallResult<()>) -> felt252 {
    match r {
        Result::Ok(_) => 'no error',
        Result::Err(e) => *e.at(0),
    }
}

fn exec_error(r: SyscallResult<Array<Span<felt252>>>) -> felt252 {
    first_error(r)
}

/// Queue a batch with `leaf`, wait out the delay, run it. Returns the batch id.
fn queue_and_run(s: @Setup, leaf: u32, tx_hash: felt252, calls: Array<Call>) -> u64 {
    let id = leaf_acc(s).pending_count();
    send(*s.account, s.tree, leaf, tx_hash, calls.clone()).unwrap();
    let p = leaf_acc(s).pending(id);
    assert_eq!(p.state, PENDING_QUEUED);
    start_cheat_block_timestamp_global(p.ready_at);
    leaf_acc(s).execute_queued(id, calls);
    id
}

/// An account with a 100-token limit on the test token, set through the delay.
fn limited() -> Setup {
    let s = setup();
    queue_and_run(@s, 0, 'set limit', array![set_limit_call(s.account, s.token, 100)]);
    start_cheat_block_timestamp_global(T0 + 10 * DELAY);
    s
}

#[test]
#[feature("safe_dispatcher")]
fn settings_wait_for_the_delay() {
    let s = setup();
    let calls = array![set_limit_call(s.account, s.token, 100)];
    assert!(leaf_acc(@s).needs_delay(calls.clone()));
    send(s.account, @s.tree, 0, 'set limit', calls.clone()).unwrap();
    // Queued, not applied
    assert_eq!(leaf_acc(@s).limit(s.token), (false, 0));
    let p = leaf_acc(@s).pending(0);
    assert_eq!(p.state, PENDING_QUEUED);
    assert_eq!(p.ready_at, T0 + DELAY);
    assert_eq!(p.expires_at, T0 + DELAY + 604800);
    assert_eq!(p.calls_hash, leaf_acc(@s).hash_calls(calls.clone()));
    // Too early
    start_cheat_block_timestamp_global(T0 + DELAY - 1);
    assert_eq!(
        exec_error(leaf_acc_safe(@s).execute_queued(0, calls.clone())), 'Leaf: delay not over'
    );
    // After the delay, anyone can run it
    start_cheat_block_timestamp_global(T0 + DELAY);
    cheat_caller_address(s.account, stranger(), CheatSpan::TargetCalls(1));
    leaf_acc(@s).execute_queued(0, calls.clone());
    assert_eq!(leaf_acc(@s).limit(s.token), (true, 100));
    assert_eq!(leaf_acc(@s).pending(0).state, PENDING_EXECUTED);
    // Only once
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(0, calls)), 'Leaf: not queued');
}

#[test]
fn queued_batch_emits_its_calls() {
    let s = setup();
    let mut spy = spy_events();
    let calls = array![set_limit_call(s.account, s.token, 100)];
    send(s.account, @s.tree, 0, 'set limit', calls.clone()).unwrap();
    let hash = leaf_acc(@s).hash_calls(calls.clone());
    spy
        .assert_emitted(
            @array![
                (
                    s.account,
                    leaf_account::account::LeafAccount::Event::Queued(
                        leaf_account::account::LeafAccount::Queued {
                            id: 0, calls_hash: hash, ready_at: T0 + DELAY, calls: calls.span(),
                        },
                    ),
                ),
            ],
        );
}

#[test]
#[feature("safe_dispatcher")]
fn queued_batch_runs_only_with_the_signed_calls() {
    let s = setup();
    send(s.account, @s.tree, 0, 'set limit', array![set_limit_call(s.account, s.token, 100)])
        .unwrap();
    start_cheat_block_timestamp_global(T0 + DELAY);
    let other = array![set_limit_call(s.account, s.token, 1000000)];
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(0, other)), 'Leaf: calls differ');
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(1, array![])), 'Leaf: not queued');
}

#[test]
#[feature("safe_dispatcher")]
fn queued_batch_expires_after_seven_days() {
    let s = setup();
    let calls = array![set_limit_call(s.account, s.token, 100)];
    send(s.account, @s.tree, 0, 'set limit', calls.clone()).unwrap();
    start_cheat_block_timestamp_global(T0 + DELAY + 604800);
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(0, calls.clone())), 'Leaf: expired');
    start_cheat_block_timestamp_global(T0 + DELAY + 604799);
    leaf_acc(@s).execute_queued(0, calls);
}

#[test]
fn transfer_within_the_limit_is_immediate() {
    let s = limited();
    send(s.account, @s.tree, 1, 'small', array![transfer_call(s.token, alice(), 100)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 100);
    assert_eq!(leaf_acc(@s).pending_count(), 1);
}

#[test]
fn transfer_above_the_limit_waits() {
    let s = limited();
    let calls = array![transfer_call(s.token, alice(), 101)];
    assert!(leaf_acc(@s).needs_delay(calls.clone()));
    send(s.account, @s.tree, 1, 'big', calls.clone()).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 0);
    let p = leaf_acc(@s).pending(1);
    assert_eq!(p.state, PENDING_QUEUED);
    start_cheat_block_timestamp_global(p.ready_at);
    leaf_acc(@s).execute_queued(1, calls);
    assert_eq!(token(@s).balance_of(alice()), 101);
}

#[test]
fn one_large_call_queues_the_whole_batch() {
    let s = limited();
    let calls = array![transfer_call(s.token, alice(), 5), transfer_call(s.token, alice(), 500)];
    send(s.account, @s.tree, 1, 'mixed', calls).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 0);
    assert_eq!(leaf_acc(@s).pending(1).state, PENDING_QUEUED);
}

#[test]
fn approvals_and_transfer_from_count_too() {
    let s = limited();
    assert!(!leaf_acc(@s).needs_delay(array![approve_call(s.token, alice(), 100)]));
    assert!(leaf_acc(@s).needs_delay(array![approve_call(s.token, alice(), 101)]));
    let big_high = approve_call(s.token, alice(), u256 { low: 0, high: 1 });
    assert!(leaf_acc(@s).needs_delay(array![big_high]));
    let mut cd: Array<felt252> = array![alice().into()];
    101_u256.serialize(ref cd);
    let inc = Call { to: s.token, selector: selector!("increase_allowance"), calldata: cd.span() };
    assert!(leaf_acc(@s).needs_delay(array![inc]));
    let inc2 = Call { to: s.token, selector: selector!("increaseAllowance"), calldata: cd.span() };
    assert!(leaf_acc(@s).needs_delay(array![inc2]));
    let mut cd: Array<felt252> = array![alice().into(), stranger().into()];
    101_u256.serialize(ref cd);
    let tf = Call { to: s.token, selector: selector!("transfer_from"), calldata: cd.span() };
    assert!(leaf_acc(@s).needs_delay(array![tf]));
    let tf2 = Call { to: s.token, selector: selector!("transferFrom"), calldata: cd.span() };
    assert!(leaf_acc(@s).needs_delay(array![tf2]));
    // Malformed calldata for a limited token counts as over the limit.
    let short = Call {
        to: s.token, selector: selector!("transfer"), calldata: array![alice().into(), 1].span(),
    };
    assert!(leaf_acc(@s).needs_delay(array![short]));
    let not_u128 = Call {
        to: s.token,
        selector: selector!("transfer"),
        calldata: array![alice().into(), 0x100000000000000000000000000000000, 0].span(),
    };
    assert!(leaf_acc(@s).needs_delay(array![not_u128]));
}

#[test]
fn tokens_without_a_limit_are_not_delayed() {
    let s = limited();
    let other = crate::utils::deploy_token();
    assert!(!leaf_acc(@s).needs_delay(array![transfer_call(other, alice(), 1000000)]));
}

#[test]
#[feature("safe_dispatcher")]
fn guardian_can_cancel() {
    let s = limited();
    let calls = array![transfer_call(s.token, alice(), 900)];
    send(s.account, @s.tree, 1, 'drain', calls.clone()).unwrap();
    start_cheat_caller_address(s.account, guardian());
    leaf_acc(@s).cancel(1);
    stop_cheat_caller_address(s.account);
    assert_eq!(leaf_acc(@s).pending(1).state, PENDING_CANCELLED);
    start_cheat_block_timestamp_global(T0 + 20 * DELAY);
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(1, calls)), 'Leaf: not queued');
    assert_eq!(token(@s).balance_of(alice()), 0);
}

#[test]
fn owner_can_cancel_without_waiting() {
    let s = limited();
    send(s.account, @s.tree, 1, 'drain', array![transfer_call(s.token, alice(), 900)]).unwrap();
    let cancel = self_call(s.account, selector!("cancel"), array![1]);
    assert!(!leaf_acc(@s).needs_delay(array![cancel]));
    send(
        s.account,
        @s.tree,
        2,
        'cancel',
        array![self_call(s.account, selector!("cancel"), array![1])],
    )
        .unwrap();
    assert_eq!(leaf_acc(@s).pending(1).state, PENDING_CANCELLED);
}

#[test]
#[feature("safe_dispatcher")]
fn strangers_cannot_cancel() {
    let s = limited();
    send(s.account, @s.tree, 1, 'drain', array![transfer_call(s.token, alice(), 900)]).unwrap();
    start_cheat_caller_address(s.account, stranger());
    assert_eq!(unit_error(leaf_acc_safe(@s).cancel(1)), 'Leaf: only account or guardian');
    stop_cheat_caller_address(s.account);
    // nothing queued under this id
    start_cheat_caller_address(s.account, guardian());
    assert_eq!(unit_error(leaf_acc_safe(@s).cancel(7)), 'Leaf: not queued');
    stop_cheat_caller_address(s.account);
}

#[test]
#[feature("safe_dispatcher")]
fn no_guardian_means_only_the_account_cancels() {
    let s = setup();
    queue_and_run(
        @s, 0, 'no guardian', array![self_call(s.account, selector!("set_guardian"), array![0])],
    );
    assert_eq!(leaf_acc(@s).guardian(), 0.try_into().unwrap());
    send(
        s.account, @s.tree, 1, 'x', array![self_call(s.account, selector!("set_delay"), array![0])],
    )
        .unwrap();
    // the zero address cannot cancel
    start_cheat_caller_address(s.account, 0.try_into().unwrap());
    assert_eq!(unit_error(leaf_acc_safe(@s).cancel(1)), 'Leaf: only account or guardian');
    stop_cheat_caller_address(s.account);
}

#[test]
fn changing_the_guardian_and_delay_waits() {
    let s = setup();
    let calls = array![
        self_call(s.account, selector!("set_guardian"), array![alice().into()]),
        self_call(s.account, selector!("set_delay"), array![7200]),
    ];
    queue_and_run(@s, 0, 'settings', calls);
    assert_eq!(leaf_acc(@s).guardian(), alice());
    assert_eq!(leaf_acc(@s).delay(), 7200);
    // The new delay applies to the next batch.
    let now = T0 + DELAY;
    send(
        s.account,
        @s.tree,
        1,
        'again',
        array![self_call(s.account, selector!("set_delay"), array![0])],
    )
        .unwrap();
    assert_eq!(leaf_acc(@s).pending(1).ready_at, now + 7200);
}

#[test]
#[feature("safe_dispatcher")]
fn delay_is_capped_at_thirty_days() {
    let s = setup();
    let calls = array![self_call(s.account, selector!("set_delay"), array![2592001])];
    send(s.account, @s.tree, 0, 'too long', calls.clone()).unwrap();
    start_cheat_block_timestamp_global(T0 + DELAY);
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(0, calls)), 'Leaf: delay too long');
}

#[test]
#[feature("safe_dispatcher")]
fn guardian_cannot_be_the_account() {
    let s = setup();
    let calls = array![self_call(s.account, selector!("set_guardian"), array![s.account.into()])];
    send(s.account, @s.tree, 0, 'self', calls.clone()).unwrap();
    start_cheat_block_timestamp_global(T0 + DELAY);
    assert_eq!(exec_error(leaf_acc_safe(@s).execute_queued(0, calls)), 'Leaf: guardian is self');
}

#[test]
fn removing_a_limit_waits() {
    let s = limited();
    queue_and_run(
        @s,
        1,
        'remove',
        array![self_call(s.account, selector!("remove_limit"), array![s.token.into()])],
    );
    assert_eq!(leaf_acc(@s).limit(s.token), (false, 0));
    assert!(!leaf_acc(@s).needs_delay(array![transfer_call(s.token, alice(), 1000)]));
}

#[test]
fn zero_delay_runs_everything_at_once() {
    let s = setup_with(0);
    let calls = array![set_limit_call(s.account, s.token, 1), transfer_call(s.token, alice(), 500)];
    assert!(!leaf_acc(@s).needs_delay(calls.clone()));
    send(s.account, @s.tree, 0, 'now', calls).unwrap();
    assert_eq!(leaf_acc(@s).limit(s.token), (true, 1));
    assert_eq!(token(@s).balance_of(alice()), 500);
    assert_eq!(leaf_acc(@s).pending_count(), 0);
}

#[test]
fn rotation_installs_the_next_tree() {
    let s = setup();
    let next = build(SEED + 1, PUB_SEED + 1, 1, 4);
    let calls = array![
        self_call(s.account, selector!("rotate_signer"), array![root(@next), 4, PUB_SEED + 1]),
    ];
    queue_and_run(@s, 0, 'rotate', calls);
    let info = leaf_acc(@s).signer_info();
    assert_eq!(info.root, root(@next));
    assert_eq!(info.epoch, 1);
    assert_eq!(info.next_leaf, 0);
    assert_eq!(info.pub_seed, PUB_SEED + 1);
    // The old tree no longer signs, even with an unused leaf.
    let r = send(s.account, @s.tree, 5, 'old key', array![transfer_call(s.token, alice(), 1)]);
    assert_eq!(first_error(r), 'Leaf: invalid signature');
    // The new tree signs from leaf 0.
    send(s.account, @next, 0, 'new key', array![transfer_call(s.token, alice(), 1)]).unwrap();
    assert_eq!(token(@s).balance_of(alice()), 1);
}

#[test]
fn rotation_needs_the_epoch_in_the_tree() {
    // A tree built for epoch 0 does not verify once the account is at epoch 1.
    let s = setup();
    let wrong = build(SEED + 2, PUB_SEED, 0, 4);
    let calls = array![
        self_call(s.account, selector!("rotate_signer"), array![root(@wrong), 4, PUB_SEED])
    ];
    queue_and_run(@s, 0, 'rotate', calls);
    let r = send(s.account, @wrong, 0, 'tx', array![]);
    assert_eq!(first_error(r), 'Leaf: invalid signature');
}

#[test]
fn rotation_refuses_a_zero_root_or_bad_height() {
    let s = setup_with(0);
    let r = send(
        s.account,
        @s.tree,
        0,
        'a',
        array![self_call(s.account, selector!("rotate_signer"), array![0, 4, 1])],
    );
    assert_eq!(first_error(r), 'Leaf: zero root');
    let r = send(
        s.account,
        @s.tree,
        1,
        'b',
        array![self_call(s.account, selector!("rotate_signer"), array![1, 2, 1])],
    );
    assert_eq!(first_error(r), 'Leaf: bad height');
}

#[test]
fn upgrade_waits_for_the_delay() {
    let s = setup();
    let calls = array![self_call(s.account, selector!("upgrade"), array![0x1234])];
    assert!(leaf_acc(@s).needs_delay(calls));
}
